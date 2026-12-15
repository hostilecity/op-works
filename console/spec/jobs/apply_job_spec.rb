require "rails_helper"

# The apply job (P2-APPROVE-APPLY, FR-S.2, AC-2.4): merge the approved head once Infra CI passed, plan the merged commit
# on main, and apply only if main didn't move and the plan is the approved one.
RSpec.describe Runs::ApplyJob do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:plan) { Runs::TerraformPlan.new(fleet_plan_with("old", "delete")) } # the change retires old
  before { plan_json(plan.instance_variable_get(:@plan)) }
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                          pr_number: 42, branch: "console/change-1", files: [ { "delete" => "tf-config/projects/fleet/instance_old.tf" } ], kind: "retire", **ChangeRequest.requested_by(operator))
  end
  let(:run) { change.apply_run }
  let!(:checks) { check_runs([ { status: "completed", conclusion: "success" } ]) }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  # Infra CI's runs on the change's own pull request (review R99-1).
  def check_runs(runs)
    runs = runs.map { { head_sha: "b" * 40, event: "pull_request", head_branch: "console/change-1", head_repository: { full_name: "hostilecity/op-works" } }.merge(_1) }
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/actions/workflows/infra-ci.yml/runs?head_sha=#{'b' * 40}&branch=console%2Fchange-1&event=pull_request&per_page=100")
      .to_return(status: 200, body: { total_count: runs.size, workflow_runs: runs }.to_json)
  end

  def pull_request(merged:, head: "b" * 40, sha: merge_sha)
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: { merged:, head: { sha: head }, merge_commit_sha: sha }.to_json)
  end

  def approve = change.approve!(actor: operator, plan_hash: change.plan_hash)

  before { answer("head", merge_sha) } # main after the merge

  it "merges the approved head, plans the merge commit on main holding the state lock, applies that plan, and refreshes the instances" do
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: merge_sha)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
    expect(merge.with(body: { sha: "b" * 40, merge_method: "merge", commit_title: "Add stg-fleet (change ##{change.id})" }.to_json)).to have_been_made # no address in git (R88-5)
    terraform = tool_calls("terraform")
    expect(terraform.map { _1["args"].first }).to eq(%w[init plan show apply])
    expect(terraform[1]["args"]).to include("-lock-timeout=5m", "-out=plan.tfplan")
    expect(terraform[1]["args"]).not_to include("-lock=false")
    expect(terraform[3]["args"]).to eq(%w[apply -input=false -no-color -lock-timeout=5m -auto-approve plan.tfplan])
    expect(tool_calls("git", "clone").sole["args"]).to include("--depth", "50", "--branch", "main")
    expect(tool_calls("git", "rev-parse").map { _1["args"].last }).to eq([ "HEAD^{commit}", "#{merge_sha}^1^{commit}" ])
    expect(lines(run).join("\n")).to include("Merged pull request #42 as ccccccc.", "Applied ccccccc.")
    expect(Run.where(job_type: "plan", root: "legacy/fleet").sole.started_by_type).to eq("system")
  end

  it "merges nothing until Infra CI has passed, and the change waits for a new approval" do
    check_runs([ { status: "in_progress" } ])
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, approved_by_label: nil, merge_sha: nil)
    expect(lines(run).last).to eq("Failed: Infra CI hasn't passed on pull request #42 yet (it's still running, or hasn't started): nothing was merged. " \
                                  "The change waits for your approval again: approve it once Infra CI has passed")
    expect(change.failure).to start_with("Infra CI hasn't passed on pull request #42 yet") # its page says why it waits again
    expect(merge).not_to have_been_made

    check_runs([ { status: "completed", conclusion: "failure" } ])
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload.state).to eq("waiting_for_approval")
    expect(lines(change.apply_run).last).to include("Infra CI failed on pull request #42 (Infra CI): nothing was merged. Its log on GitHub says why.")
    check_runs([ { status: "completed", conclusion: "cancelled" } ])
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(lines(change.apply_run).last).to eq("Failed: Infra CI was cancelled on pull request #42: nothing was merged. Re-run it in GitHub, then approve the change again once it has passed")
    check_runs([])
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(lines(change.apply_run).last).to include("still running, or hasn't started")
    expect(fake.join("calls")).not_to exist
  end

  it "applies nothing when main moved after the plan: the merged commit's plan waits for a new approval (AC)" do
    answer("parent", "e" * 40) # another commit landed on main between the plan and the merge
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "needs_approval")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha:, head_sha: merge_sha, base_sha: nil, plan_run: run, approved_plan_hash: nil)
    expect(lines(run).last).to eq("Failed: main moved after the approved plan: nothing was applied, and the new plan waits for approval")
    expect(tool_calls("terraform", "apply")).to be_empty

    # Approving the new plan applies main as it is, without merging again.
    FileUtils.rm(fake.join("calls"))
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload.state).to eq("applied")
    expect(tool_calls("terraform", "apply").size).to eq(1)
    expect(merge).to have_been_made.once
  end

  it "applies nothing when main moved again after the merge, or after a later plan" do
    answer("head", "f" * 40)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "f" * 40)
    approve
    answer("head", "9" * 40)
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "9" * 40)
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "applies nothing when the merged commit's plan isn't the approved one" do
    json = fleet_plan_with("old", "delete")
    json["resource_changes"] << { "address" => "module.fleet.vsphere_virtual_machine.this", "module_address" => "module.fleet", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => [ "update" ], "before" => { "num_cpus" => 1 }, "after" => { "num_cpus" => 8 } } }
    plan_json(json)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: Runs::TerraformPlan.new(json).fingerprint)
    expect(lines(run).last).to include("the merged commit's plan isn't the approved one")
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "fails the change, leaving it merged for Plan again, when GitHub refuses the merge or the apply fails" do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 409, body: { message: "Head branch was modified" }.to_json)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "the pull request's head moved after the approval: nothing was merged")

    other = ChangeRequest.create!(change.attributes.slice("root", "title", "kind", "files", "plan_hash", "head_sha", "base_sha", "branch", "requested_by_type", "requested_by_id", "requested_by_label").merge("pr_number" => 42, "state" => "waiting_for_approval"))
    merge.to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json)
    answer("apply_fails", "")
    other.approve!(actor: operator, plan_hash: other.plan_hash)
    described_class.perform_now(other.apply_run_id)
    expect(other.reload).to have_attributes(state: "failed", merge_sha:, failure: include("exited with status 1"))
    expect(other.apply_run.failure_reason).to eq("exit_status")
  end

  it "refuses a plan that destroys a protected instance, applying nothing" do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, protected: true)
    json = fleet_plan_with("old", "delete")
    json["resource_changes"] << { "address" => "module.sandbox.vsphere_virtual_machine.this", "module_address" => "module.sandbox", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => [ "delete" ], "before" => {}, "after" => nil } }
    plan_json(json)
    change.update!(plan_hash: Runs::TerraformPlan.new(json).fingerprint)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "failed", failure: include("sandbox, which is protected"))
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "won't run without an approval" do
    change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
    applying = Runs.start!(job_type: "apply", parameters: { root: "legacy/fleet", change_request: change.id }, actor: operator)
    described_class.perform_now(applying.id)
    expect(change.reload).to have_attributes(state: "failed", failure: "the change has no approval")
    expect(merge).not_to have_been_made
  end

  it "carries on when the merge's answer was lost but GitHub merged the approved head, and fails honestly when it didn't (review R88-2)" do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_timeout
    pull_request(merged: true)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)

    other = ChangeRequest.create!(change.attributes.slice("root", "title", "kind", "files", "plan_hash", "head_sha", "base_sha", "branch", "requested_by_type", "requested_by_id", "requested_by_label")
                                    .merge("pr_number" => 42, "state" => "waiting_for_approval"))
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 405, body: { message: "Pull Request is not mergeable" }.to_json)
    pull_request(merged: false, sha: nil)
    other.approve!(actor: operator, plan_hash: other.plan_hash)
    described_class.perform_now(other.apply_run_id)
    expect(other.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "GitHub wouldn't merge pull request #42 (HTTP 405: Pull Request is not mergeable)")
    expect(other.plan_again?).to be(true) # Plan again asks GitHub once more
    pull_request(merged: true, head: "9" * 40) # merged, but not at the approved head
    expect { Integrations::Github.new(repository: "hostilecity/op-works", token:).merged_commit(42, head: "b" * 40) }.not_to raise_error
  end

  it "keeps a successful apply successful when the refresh can't start (review R88-8)" do
    allow(Runs).to receive(:refresh_plans!).and_raise(ActiveRecord::ConnectionTimeoutError)
    approve
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(change.reload.state).to eq("applied")
    expect(lines(run).last).to include("Couldn't start a plan to refresh the instances")
  end

  it "retires the VM's host in fleet-cmdb in a run of its own once the retire is applied, or says to do it by hand (ADR 0015)" do
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "unchecked", fleet_note: include("fleet-cmdb isn't set up (Settings, Integrations, and fleet_cmdb_dashboard_url"))
    expect(Run.where(job_type: "fleet_retire")).to be_empty

    Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
    stub_fleet_cmdb_dashboard
    change.update_columns(state: "applying", fleet_state: nil, fleet_note: nil, merge_sha: nil)
    run.update_columns(state: "queued")
    described_class.perform_now(run.id)
    retire = Run.find_by!(job_type: "fleet_retire")
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retiring", fleet_run: retire)
    expect(retire).to have_attributes(parameters: { "tenant" => "legacy/fleet", "change_request" => change.id }, started_by_id: operator.id)
    expect(lines(run).last).to eq("Retiring old's host in fleet-cmdb in a run of its own.")
  end

  it "says when a retired VM in a tenant held some of its tenant's egress (review of #230)" do
    new_tenant!("fleet", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt9")
    Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true, network: "tenant")
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => "old", "state" => { "network" => "tenant", "tenant" => "fleet", "host" => "old-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                                                                 "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] } } } ])
    approve
    described_class.perform_now(run.id)
    expect(lines(run)).to include("Tenant fleet loses egress to smtp_relay on 587/tcp when old's access file is removed: add it on another of its VMs once that's applied.")
  end

  it "keeps a successful retire applied when its fleet-cmdb run can't start" do
    allow_any_instance_of(ChangeRequest).to receive(:retire_fleet_host!).and_raise(ActiveRecord::ConnectionTimeoutError)
    approve
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(change.reload.state).to eq("applied")
    expect(lines(run).last).to eq("Couldn't start retiring the host in fleet-cmdb (ConnectionTimeoutError); the change's page offers it again.")
  end

  it "applies with the requested VM's token, then forgets it; an expired token can't be approved (P2-REQUEST)" do
    token = "fleet_prereg_#{'t' * 40}"
    change.update!(kind: "request", files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
                                           "fleet_agent" => true, "image_ovf" => "/rails/storage/images/d.ova" } } ])
    requested = fleet_plan_with("stg-fleet", "create")
    plan_json(requested)
    change.update!(plan_hash: Runs::TerraformPlan.new(requested).fingerprint)
    change.seal_token!(token)
    # A retired VM's row, of the same name: the new VM's now, so it takes whether the new one grows its disk (VM-ONE-SHAPE).
    old = Instance.create!(tenant: "legacy/fleet", name: "stg-fleet", address: "module.stg-fleet", removed_at: 1.day.ago, guest_grows_disk: true)
    travel_to(25.hours.from_now) { expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false) }
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "applied", token_box: nil, token_saved_at: nil, guest_grows_disk: false)
    expect(old.reload.guest_grows_disk).to be(false)
    expect(tool_calls("terraform", "apply").sole["env"]).to include("TF_VAR_fleet_token_stg_fleet" => token)
    expect(lines(run).join("\n")).not_to include(token)
  end

  describe "a fleet agent version change (FR-1.5, review R106-2)" do
    let(:change) do
      ChangeRequest.create!(root: ChangeRequest.agent_version_root, title: "Fleet agent 0.2.0 for new VMs", state: "waiting_for_approval", plan_hash: plan.fingerprint,
                            head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1", files: [ { "agent_version" => "0.2.0" } ],
                            kind: "agent_version", **ChangeRequest.requested_by(operator))
    end

    it "merges it and applies nothing, carrying nothing else on main along" do
      approve
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(state: "applied", merge_sha:)
      expect(merge).to have_been_made
      expect(fake.join("calls")).not_to exist # no clone, no terraform
      expect(lines(run).join("\n")).to include("Merged: VMs requested and images built from now on use fleet agent 0.2.0. Nothing to apply: no VM changes.")
      expect(Run.where(job_type: "plan")).to be_empty # no instance changed
    end

    it "settles one merged before, whose apply stopped, without merging again" do
      change.update!(merge_sha:, merged_at: Time.current)
      approve
      described_class.perform_now(run.id)
      expect(change.reload.state).to eq("applied")
      expect(merge).not_to have_been_made
    end
  end
end
