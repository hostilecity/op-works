require "rails_helper"

# The apply job (P2-APPROVE-APPLY, FR-S.2, AC-2.4): merge the approved head once Infra CI passed, plan the merged commit
# on main, and apply only if main didn't move and the plan is the approved one.
RSpec.describe Runs::ApplyJob do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:plan) { Runs::TerraformPlan.parse(file_fixture("plan_fleet.json").read) }
  let(:change) do
    ChangeRequest.create!(project: "fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                          pr_number: 42, branch: "console/change-1", files: [ { "delete" => "tf-config/projects/fleet/instance_old.tf" } ], **ChangeRequest.requested_by(operator))
  end
  let(:run) { change.apply_run }
  let!(:checks) { check_runs([ { status: "completed", conclusion: "success", name: "Terraform (fleet)" }, { status: "completed", conclusion: "skipped", name: "Console" } ]) }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def check_runs(runs) = stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/commits/#{'b' * 40}/check-runs?per_page=100").to_return(status: 200, body: { check_runs: runs }.to_json)

  def approve = change.approve!(actor: operator, plan_hash: change.plan_hash)

  before { answer("head", merge_sha) } # main after the merge

  it "merges the approved head, plans the merge commit on main holding the state lock, applies that plan, and refreshes the instances" do
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: merge_sha)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
    expect(merge.with(body: hash_including("sha" => "b" * 40, "merge_method" => "merge"))).to have_been_made
    terraform = tool_calls("terraform")
    expect(terraform.map { _1["args"].first }).to eq(%w[init plan show apply])
    expect(terraform[1]["args"]).to include("-lock-timeout=5m", "-out=plan.tfplan")
    expect(terraform[1]["args"]).not_to include("-lock=false")
    expect(terraform[3]["args"]).to eq(%w[apply -input=false -no-color -lock-timeout=5m -auto-approve plan.tfplan])
    expect(tool_calls("git", "clone").sole["args"]).to include("--depth", "50", "--branch", "main")
    expect(tool_calls("git", "rev-parse").map { _1["args"].last }).to eq([ "HEAD^{commit}", "#{merge_sha}^1^{commit}" ])
    expect(lines(run).join("\n")).to include("Merged pull request #42 as ccccccc.", "Applied ccccccc.")
    expect(Run.where(job_type: "plan", project: "fleet").sole.started_by_type).to eq("system")
  end

  it "merges nothing until Infra CI has passed, and the change waits for a new approval" do
    check_runs([ { status: "in_progress", name: "Terraform (fleet)" } ])
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, approved_by_label: nil, merge_sha: nil)
    expect(lines(run).last).to eq("Failed: Infra CI is still running on the pull request: approve again once it has passed")
    expect(merge).not_to have_been_made

    check_runs([ { status: "completed", conclusion: "failure", name: "Terraform (fleet)" } ])
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload.state).to eq("waiting_for_approval")
    expect(lines(change.apply_run).last).to include("Infra CI failed on the pull request (Terraform (fleet)): nothing was merged")
    check_runs([])
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(lines(change.apply_run).last).to include("still running")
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
    json = JSON.parse(file_fixture("plan_fleet.json").read)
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

    other = ChangeRequest.create!(change.attributes.slice("project", "title", "files", "plan_hash", "head_sha", "base_sha", "branch", "requested_by_type", "requested_by_id", "requested_by_label").merge("pr_number" => 42, "state" => "waiting_for_approval"))
    merge.to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json)
    answer("apply_fails", "")
    other.approve!(actor: operator, plan_hash: other.plan_hash)
    described_class.perform_now(other.apply_run_id)
    expect(other.reload).to have_attributes(state: "failed", merge_sha:, failure: include("exited with status 1"))
    expect(other.apply_run.failure_reason).to eq("exit_status")
  end

  it "refuses a plan that destroys a protected instance, applying nothing" do
    Instance.create!(project: "fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, protected: true)
    json = JSON.parse(file_fixture("plan_fleet.json").read)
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
    applying = Runs.start!(job_type: "apply", parameters: { project: "fleet", change_request: change.id }, actor: operator)
    described_class.perform_now(applying.id)
    expect(change.reload).to have_attributes(state: "failed", failure: "the change has no approval")
    expect(merge).not_to have_been_made
  end
end
