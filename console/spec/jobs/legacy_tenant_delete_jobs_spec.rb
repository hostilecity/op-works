require "rails_helper"

# Deleting an emptied legacy tenant (LEGACY-TENANT-DELETE, ADR 0023 point 3): a plan of its root records what its card
# needs; the propose run checks its folder and state, plans it on main and pushes one commit deleting the folder; the
# apply checks it all again under the root's lock, merges, and marks the tenant deleted, applying nothing.
RSpec.describe "Legacy tenant deletion jobs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:folder) { "tf-config/projects/homealert" }
  let(:tenant) { Tenant.find_by!(key: "legacy/homealert") }
  let(:empty_plan) { { "format_version" => "1.2", "resource_changes" => [], "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => {} } } } }
  let(:backend) { %(terraform {\n  backend "gcs" {\n    bucket = "tf-state-example"\n    prefix = "projects/homealert"\n  }\n}\n) }
  let(:root_files) { { "backend.tf" => backend, "providers.tf" => %(provider "vsphere" {}\n), "variables.tf" => %(variable "vsphere_server" {}\n) } }

  def state(*resources) = answer("state.json", { version: 4, terraform_version: "1.17.3", serial: 9, lineage: "x", resources: }.to_json)

  def check_runs(change, *answers) = stub_ci(*(answers.presence || [ ci_passed ]), branch: change.branch)

  before do
    FileUtils.mkdir_p(fake.join("files", folder))
    root_files.each { |name, text| fake.join("files", folder, name).write(text) }
    plan_json(empty_plan)
    answer("plan_exit", "0")
    state
    # A folder's tree on a commit, as git rev-parse --verify --quiet <commit>:<folder> gives it: tree_<commit>, or none.
    tree = %(--quiet\) f="#{fake}/tree_$(printf %s "$4" | cut -c1-40)"; [ -f "$f" ] && cat "$f" || exit 1 ;;)
    fake.join("git").write(fake.join("git").read.sub('rev-parse) case "$3" in', "rev-parse) case \"$3\" in #{tree}"))
    answer("tree_#{'a' * 40}", "#{'e' * 40}\n")
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, %r{https://api.github.com/repos/hostilecity/op-works/pulls/\d+/merge})
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def plan_run(root = "legacy/homealert") = Runs.start!(job_type: "plan", parameters: { root: }, actor: operator)

  # A plan of the root, as Check again or the hourly refresh starts it: what the card needs.
  def read_root!
    run = plan_run
    Runs::PlanJob.perform_now(run.id)
    run.reload
  end

  def propose(change)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    change.reload
  end

  def proposed
    read_root!
    propose(LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator))
  end

  def apply(change)
    check_runs(change)
    answer("head", "a" * 40) # main, under the pull request
    change.approve!(actor: operator, plan_hash: change.plan_hash) or raise "not approved"
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  describe "a plan of a legacy root" do
    it "records its state's managed resources, read for the bucket and its prefix without the apply lock, its files and port groups, with the run" do
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      fake.join("files", folder, "providers.tf").write(%(  tenant_port_group = try(var.tenants["homealert"].interface, null)\n))
      state({ mode: "data", type: "vsphere_datacenter", name: "dc", module: "module.placement" }, { mode: "managed", type: "vsphere_virtual_machine", name: "this", module: "module.security" })
      run = read_root!
      expect(run).to have_attributes(state: "succeeded", summary: "No changes.")
      expect(Runs::TerraformLock).not_to have_received(:hold) # an apply may run meanwhile (review of #250)
      expect(tenant.reload).to have_attributes(root_resources: 1, root_checked_at: be_present, root_check_run: run, root_files: %w[backend.tf providers.tf variables.tf],
                                               root_port_groups: %w[homealert])
      pull = tool_calls("terraform", "state").sole
      expect(pull["args"]).to eq(%w[state pull])
      expect(pull["dir"]).to end_with("/scratch/repo/#{folder}")
      expect(pull["env"].keys.grep(/\ATF_VAR_/)).to be_empty # the state bucket's key alone
      expect(tool_calls("terraform", "init").last["args"]).to eq(%w[init -input=false -no-color -reconfigure -backend-config=bucket=tf-state-example -backend-config=prefix=projects/homealert])
      expect(lines(run)).to include("homealert (Legacy)'s state holds 1 managed resource.")
      expect(lines(run).join("\n")).not_to include("vsphere_datacenter") # nothing of the state is logged
    end

    it "keeps the last reading when the state can't be read, never failing the plan, while an apply holds the root" do
      run = read_root!
      expect(tenant.reload.root_check_run).to eq(run)
      answer("state.json", { version: 3, modules: [] }.to_json)
      Runs::TerraformLock.hold("legacy/homealert") do # an apply holds the root now, on another connection's behalf
        later = read_root!
        expect(later.state).to eq("succeeded")
        expect(lines(later)).to include("Couldn't read tf-config/projects/homealert's state for its Delete card " \
                                        "(terraform state pull gave a state the console can't read (not version 4 with a list of resources): nothing was read as empty): it keeps its last reading.")
      end
      expect(tenant.reload.root_check_run).to eq(run)
      allow_any_instance_of(Runs::PlanJob).to receive(:root_contents).and_raise(Errno::EACCES)
      expect(read_root!.state).to eq("succeeded")
      expect(tenant.reload.root_check_run).to eq(run)
    end

    it "records a root whose backend.tf isn't the bucket's gcs backend at its prefix as unreadable, which the card refuses" do
      {
        %(terraform {\n  backend "gcs" {\n    bucket = "tf-state-example"\n    prefix = "projects/elsewhere"\n  }\n}\n) => "prefix",
        %(terraform {\n  backend "local" {}\n}\n) => "local",
        %(terraform {\n  backend "gcs" {\n    bucket = "other"\n    prefix = "projects/homealert"\n  }\n}\n) => "bucket",
        "" => "none"
      }.each do |text, what|
        fake.join("files", folder, "backend.tf").write(text)
        run = read_root!
        expect(tenant.reload).to have_attributes(root_resources: nil, root_check_run: run), what
        expect(lines(run)).to include("#{folder}/backend.tf isn't the state bucket's gcs backend at prefix projects/homealert (bucket tf-state-example): its state wasn't read for its Delete card.")
        expect(LegacyTenantDeletion.new(tenant:).refusal)
          .to eq("Plan ##{run.id} couldn't read its state: its backend.tf isn't the state bucket's gcs backend at projects/homealert. Fix it by hand, then Check again.")
      end
      expect(tool_calls("terraform", "state")).to be_empty
      fake.join("files", folder, "backend.tf").write(%(terraform {\n  backend "gcs" {\n    prefix = "projects/homealert"\n  }\n}\n)) # the bucket from -backend-config
      read_root!
      expect(tenant.reload.root_resources).to eq(0)
    end

    it "records nothing for a tenant deleted since the run was queued, nor for a new tenant's or a system root" do
      run = plan_run
      tenant.update!(deleted_at: Time.current)
      Runs::PlanJob.perform_now(run.id)
      expect(tenant.reload.root_checked_at).to be_nil
      expect(tool_calls("terraform", "state")).to be_empty
    end
  end

  describe "proposing" do
    it "checks the folder and the state under the root's lock, plans main, and pushes one commit deleting the whole folder" do
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      change = proposed
      expect(change).to have_attributes(state: "waiting_for_approval", pr_number: 42, base_sha: "a" * 40, head_sha: "b" * 40, plan_hash: be_present)
      expect(change.plan_run).to have_attributes(summary: "No changes.", commit_sha: "a" * 40)
      expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", folder ])
      expect(tool_calls("git", "push").size).to eq(1)
      plan = tool_calls("terraform", "plan").last
      expect(plan["dir"]).to end_with("/scratch/repo/#{folder}") # never in the tree the commit is made from
      expect(plan["args"]).to include("-lock-timeout=5m")
      expect(tool_calls("terraform", "state").last["dir"]).to end_with("/scratch/repo/#{folder}")
      expect(Runs::TerraformLock).to have_received(:hold).with("legacy/homealert").once # the propose run's
      expect(tenant.reload).to have_attributes(root_resources: 0, root_check_run: change.plan_run, root_files: %w[backend.tf providers.tf variables.tf])
      expect(lines(change.plan_run)).to include("homealert (Legacy)'s state holds no managed resource and its plan shows no changes: its folder can go.",
                                                "Deleted #{folder}/backend.tf", "Deleted #{folder}/providers.tf", "Deleted #{folder}/variables.tf")
      expect(lines(change.plan_run).last).to eq("No changes. (#{folder} on main, before the deletion) Waiting for approval: https://github.com/hostilecity/op-works/pull/42")
      body = nil
      expect(a_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").with { body = JSON.parse(_1.body)["body"] }).to have_been_made
      expect(body).to include("Deletes the emptied legacy tenant homealert (Legacy)'s whole root folder, `#{folder}/`, hand-written files included",
                              "The state object `projects/homealert/default.tfstate` stays in the bucket", "- `#{folder}/providers.tf`")
    end

    it "is refused while the state holds a managed resource, or the plan isn't empty, deleting and pushing nothing" do
      read_root!
      change = LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)
      state({ mode: "managed", type: "vsphere_virtual_machine", name: "this", module: "module.security" })
      expect(propose(change)).to have_attributes(state: "failed",
                                                 failure: "homealert (Legacy)'s state holds 1 managed resource (module.security.vsphere_virtual_machine.this): retire or move them out first; nothing was deleted")
      expect(tenant.reload.root_resources).to eq(1)
      expect(tool_calls("git", "push")).to be_empty

      state
      read_root!
      change = LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)
      plan_json(fleet_plan_with("security", "update")) # main changed after the card's reading
      change = propose(change)
      expect(change.failure).to start_with("homealert (Legacy)'s plan shows \"")
      expect(change.failure).to end_with(%(", not "No changes.": apply main or fix its root by hand first; nothing was deleted))
    end

    it "is refused while the folder still holds a VM's file or passes a port group, or the state can't be read" do
      read_root!
      change = LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)
      fake.join("files", folder, "removed_security.tf").write("removed {}\n")
      expect(propose(change).failure).to eq("#{folder} still holds removed_security.tf on main: retire or move its instances, and tidy their moves, first; nothing was deleted")
      fake.join("files", folder, "removed_security.tf").delete

      fake.join("files", folder, "providers.tf").write(%(  tenant_port_group = try(var.tenants["homealert"].interface, null)\n))
      read_root!
      tenant.reload.update!(root_port_groups: []) # main changed after the card's reading
      change = propose(LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator))
      expect(change.failure).to eq("#{folder}/providers.tf still passes tenant homealert's port group: remove that line in a reviewed hand edit first; nothing was deleted")
      fake.join("files", folder, "providers.tf").write(root_files["providers.tf"])

      read_root!
      change = LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)
      answer("state.json", "[]")
      expect(propose(change).failure).to eq("terraform state pull gave a state the console can't read (not version 4 with a list of resources): nothing was read as empty")
      expect(tool_calls("git", "push")).to be_empty
    end

    it "is refused, reading no state, when backend.tf isn't the bucket's gcs backend at the tenant's prefix" do
      read_root!
      change = LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)
      fake.join("files", folder, "backend.tf").write(backend.sub("projects/homealert", "projects/fleet"))
      expect(propose(change).failure).to eq("#{folder}/backend.tf isn't the state bucket's gcs backend at prefix projects/homealert (bucket tf-state-example): " \
                                            "fix it in a reviewed hand edit first; nothing was deleted")
      expect(tool_calls("terraform", "state").size).to eq(1) # the card's plan's, before the edit
      expect(tool_calls("git", "push")).to be_empty
    end

    it "is refused when the writer refuses the folder, or the tenant was deleted meanwhile" do
      read_root!
      change = LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)
      FileUtils.mkdir_p(fake.join("files", folder, "modules"))
      fake.join("files", folder, "modules", "x.tf").write("")
      expect(propose(change).failure).to eq("#{folder}/modules isn't a regular file: the console removes a root folder only as plain files, never through a link.")
      expect(tool_calls("git", "commit")).to be_empty
      FileUtils.rm_rf(fake.join("files", folder, "modules"))

      read_root!
      change = LegacyTenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)
      tenant.update!(deleted_at: Time.current)
      expect(propose(change).failure).to eq("homealert (Legacy) isn't a current legacy tenant")
    end
  end

  describe "applying" do
    it "checks it all again under the root's lock, merges, applies nothing and marks the tenant deleted" do
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      change = apply(proposed)
      expect(change).to have_attributes(state: "applied", merge_sha:)
      expect(tenant.reload).to have_attributes(deleted_at: be_present, delete_change_request: change)
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(tool_calls("terraform", "state").size).to eq(3) # the card's plan, the proposal, and again before the merge
      expect(Runs::TerraformLock).to have_received(:hold).with("legacy/homealert").twice # the proposal's, and the apply's
      expect(a_request(:put, %r{/pulls/42/merge})).to have_been_made.once
      expect(lines(change.apply_run).last).to eq("homealert (Legacy) is deleted: its folder left main with merge ccccccc, and nothing was applied. " \
                                                 "Its empty state object projects/homealert/default.tfstate stays in the bucket for you to delete by hand.")
      expect(tool_calls("git", "fetch").sole["args"]).to eq([ "fetch", "--quiet", "--depth=1", "origin", merge_sha ])
      header = ->(use) { "AUTHORIZATION: basic #{Base64.strict_encode64("x-access-token:#{infrastructure_token(use)}")}" }
      expect(tool_calls("git", "fetch").sole["env"]["GIT_CONFIG_VALUE_0"]).to eq(header.("clone")) # a fetch's own token, Contents read only
      expect(tool_calls("git", "push").map { _1["env"]["GIT_CONFIG_VALUE_0"] }).to all(eq(header.("push")))
      event = AuditEvent.where(action: Audit::Actions::TENANT_DELETED).sole
      expect(event).to have_attributes(target_label: "Tenant homealert (Legacy)", changeset: { "root" => folder, "change_request" => change.id, "merge" => merge_sha })
      expect(Tenants::Roots.vm).not_to include("legacy/homealert")
      expect(change.reload.update!(failure: nil)).to be(true) # the change still saves with its root gone
    end

    it "records its one step after its checks and merge (CHANGE-STEPS)", :records_steps do
      expect(steps_of(apply(proposed))).to eq([ "final_checks done", "delete_tenant done" ])
    end

    it "waits for CI before taking the root's lock for the merge (review of #253)" do
      change = proposed
      check_runs(change, [ { status: "in_progress" } ], [ { status: "in_progress" } ], ci_passed)
      answer("head", "a" * 40)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      expect(until_unparked(Runs::ApplyJob, change.reload.apply_run)).to eq(2)
      expect(Runs::TerraformLock).to have_received(:hold).with("legacy/homealert").once # only once CI passed, for the merge
      expect(change.reload).to have_attributes(state: "applied", merge_sha:)
      expect(lines(change.apply_run)).to include("Waiting for CI on pull request #42: Infra CI running and Console CI running.")
    end

    it "merges nothing, and waits again, when the state holds a resource now, the folder changed or the tenant isn't empty" do
      change = proposed
      state({ mode: "managed", type: "cloudflare_record", name: "this", module: "module.security" })
      change = apply(change)
      expect(change).to have_attributes(state: "waiting_for_approval", merge_sha: nil, approved_plan_hash: nil)
      expect(lines(change.apply_run).last).to start_with("Failed: homealert (Legacy)'s state holds 1 managed resource")
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false) # the card's reading refuses it until it's read again
      state
      read_root!

      answer("tree_#{'a' * 40}", "#{'d' * 40}\n")
      answer("tree_#{'f' * 40}", "#{'e' * 40}\n")
      change.update_columns(base_sha: "f" * 40)
      change = apply(change)
      expect(lines(change.apply_run).last).to eq("Failed: #{folder} on main isn't as it was when the deletion was planned: reject this change and delete it again; nothing was merged")
      fake.join("tree_#{'f' * 40}").delete
      change = apply(change)
      expect(change.state).to eq("waiting_for_approval")
      expect(lines(change.apply_run).last).to eq("Failed: the approved plan's commit fffffff isn't in main's last 50 commits, so its folder can't be compared: " \
                                                 "reject this change and delete it again; nothing was merged")
      change.update_columns(base_sha: "a" * 40)

      Instance.create!(tenant: "legacy/homealert", name: "security", address: "module.security", in_git: true, in_state: true)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false) # checked at approval
      change.update_columns(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: "b" * 40, approved_base_sha: "a" * 40)
      Runs::ApplyJob.perform_now(Runs.start!(job_type: "apply", parameters: { root: "legacy/homealert", change_request: change.id }, actor: operator).id)
      expect(change.reload.state).to eq("waiting_for_approval")
      expect(lines(Run.where(job_type: "apply").order(:id).last).last).to eq("Failed: homealert (Legacy) still has security: move or retire it first; nothing was merged")
      Instance.delete_all

      check_runs(change)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      change.update_columns(approved_plan_hash: "0" * 64)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("waiting_for_approval")
      expect(lines(change.apply_run).last).to eq("Failed: main's plan of homealert (Legacy) isn't the approved one; nothing was merged")
      expect(a_request(:put, %r{/merge})).not_to have_been_made
      expect(tenant.reload.deleted_at).to be_nil
    end

    it "is refused while a move holds the root, or without an approval" do
      change = proposed
      move = ChangeRequest.new(root: "legacy/fleet", kind: "move", title: "m", state: "applied", files: [ {} ], target_path: "tf-config/projects/fleet/instance_m.tf",
                               **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
      check_runs(change)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      RootHold.take!(move, [ "legacy/homealert" ])
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("waiting_for_approval")
      expect(lines(change.apply_run).last).to eq("Failed: Tenant homealert (Legacy) is held by move ##{move.id} (m): resume or finish it first; nothing was merged")
      RootHold.delete_all

      change.update_columns(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: nil)
      Runs::ApplyJob.perform_now(Runs.start!(job_type: "apply", parameters: { root: "legacy/homealert", change_request: change.id }, actor: operator).id)
      expect(change.reload).to have_attributes(state: "failed", failure: "the change has no approval")
      change.update_columns(state: "applying", approved_head_sha: "b" * 40, merge_sha:, merged_at: Time.current)
      Runs::ApplyJob.perform_now(Runs.start!(job_type: "apply", parameters: { root: "legacy/homealert", change_request: change.id }, actor: operator).id)
      expect(change.reload.failure).to eq("it's merged already: Plan again it from its page")
    end

    it "settles a deletion merged whose apply stopped: Plan again marks it applied and audits it, as nothing is left to plan" do
      change = proposed
      allow_any_instance_of(Tenant).to receive(:legacy_deleted!).and_raise(ActiveRecord::StatementInvalid, "the database went away")
      change = apply(change)
      expect(change).to have_attributes(state: "failed", merge_sha:, plan_again?: true)
      expect(tenant.reload.deleted_at).to be_nil
      allow_any_instance_of(Tenant).to receive(:legacy_deleted!).and_call_original

      answer("head", "d" * 40) # main after the merge: no folder
      expect(change.plan_again!(actor: operator)).to be(true)
      change = propose(change)
      expect(change.state).to eq("applied")
      expect(tenant.reload).to have_attributes(deleted_at: be_present, delete_change_request: change)
      expect(lines(Run.where(job_type: "propose").order(:id).last).last).to start_with("homealert (Legacy) is deleted: its folder left main with merge #{merge_sha.first(7)}")
      expect(AuditEvent.where(action: Audit::Actions::TENANT_DELETED).sole).to have_attributes(actor_label: operator.email, changeset: include("change_request" => change.id))
      expect { tenant.legacy_deleted!(ChangeRequest.new(kind: "retire", root: "legacy/homealert")) }.to raise_error(ArgumentError, "legacy/homealert isn't a legacy tenant's deletion's to mark")
    end

    it "fails for attention, never marking the tenant deleted, when the merge left the folder on main" do
      change = proposed
      answer("tree_#{merge_sha}", "#{'9' * 40}\n") # a file pushed to the folder between the tree check and the merge
      change = apply(change)
      expect(change).to have_attributes(state: "failed", merge_sha:, plan_again?: true,
                                        failure: "#{folder} is still on main at ccccccc: main moved under the merge, and what was added there outlived it. " \
                                                 "Remove the folder by hand in a reviewed pull request, then Plan again this change; the tenant isn't marked deleted")
      expect(tenant.reload.deleted_at).to be_nil
      expect(AuditEvent.where(action: Audit::Actions::TENANT_DELETED)).to be_empty

      answer("head", "d" * 40)
      answer("tree_#{'d' * 40}", "#{'9' * 40}\n") # not removed yet
      change.plan_again!(actor: operator)
      expect(propose(change)).to have_attributes(state: "failed", failure: start_with("#{folder} is still on main at ddddddd"))
      fake.join("tree_#{'d' * 40}").delete
      change.plan_again!(actor: operator)
      expect(propose(change).state).to eq("applied")
      expect(tenant.reload.deleted_at).to be_present
    end
  end
end
