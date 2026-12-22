require "rails_helper"

# A services change (P4-INSTALL, FR-4.2, FR-S.2): proposed as a pull request checked by Ansible, then merged and applied
# by Ansible once approved, only while main's file is the one approved.
RSpec.describe "Services change jobs" do
  include_context "terraform stand-ins"

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:services) { { "docker" => {}, "postgres" => { "app_user" => "shadetree", "app_databases" => [ "shadetree_staging" ], "app_password" => { "secret" => "STG_DB_PASSWORD" } } } }
  let(:file) { Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services:, catalog:) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:hostvars) { { "stg-shadetree-vm.hostilecity.net" => { "instance_tenant" => "legacy/shadetree", "instance_name" => "stg-shadetree", "postgres_app_password" => "{{ lookup('env', 'STG_DB_PASSWORD') }}" } } }

  # The stand-in's git answers HEAD:ansible with HEAD's id.
  def fingerprint(content, tree: File.read(fake.join("head")).strip) = Runs::ServicesPlan.for(content, tree, nil).fingerprint

  def recap(changed: 0, unreachable: 0, failed: 0) = answer("recap", "stg-shadetree-vm.hostilecity.net : ok=9 changed=#{changed} unreachable=#{unreachable} failed=#{failed} skipped=0")

  def propose = ChangeRequest.propose!(root: "legacy/shadetree", title: "Services on stg-shadetree", kind: "services", actor: operator,
                                       files: [ { "services" => { "name" => "stg-shadetree", "services" => services } } ])

  before do
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: ssh_key, actor: operator) }
    ServiceSecret.put!(name: "STG_DB_PASSWORD", value: "staging-database-password", actor: operator)
    FileUtils.mkdir_p(fake.join("files/ansible"))
    answer("inventory.json", { "_meta" => { "hostvars" => hostvars } }.to_json)
    recap
    record = %(ruby -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      "ansible-playbook" => %(echo "PLAY RECAP ****"; cat "#{fake}/recap"; echo) }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob ].each { stub_const("#{_1}::WORKSPACES", -> { workspaces }) }
    stub_const("Runs::ServiceProposeJob::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    stub_const("Runs::ServiceApplyJob::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
  end

  describe Runs::ServiceProposeJob do
    it "writes the services file on a branch, opens the pull request, checks it with Ansible from the branch, and binds approval to its bytes" do
      change = propose
      run = Run.find_by!(job_type: "service_propose")
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", commit_sha: "b" * 40, summary: "Ansible's check: nothing would change.")
      expect(change.reload).to have_attributes(state: "waiting_for_approval", pr_number: 42, head_sha: "b" * 40, base_sha: main_sha,
                                               plan_hash: fingerprint(file.content), needs_power_off: false)
      expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "tf-config/projects/shadetree/instance_stg-shadetree.services.yml" ])
      playbook = tool_calls("ansible-playbook").sole
      expect(playbook["args"]).to include("--limit", "stg-shadetree-vm.hostilecity.net", "--check")
      expect(playbook["env"]["STG_DB_PASSWORD"]).to eq("staging-database-password")
      expect(tool_calls("terraform")).to be_empty
      expect(lines(run).join("\n")).to include("Created tf-config/projects/shadetree/instance_stg-shadetree.services.yml", "Waiting for approval: https://github.com/hostilecity/op-works/pull/42")
    end

    it "shows a check that couldn't finish, or that would change tasks, without refusing it" do
      recap(failed: 1)
      change = propose
      run = Run.find_by!(job_type: "service_propose")
      described_class.perform_now(run.id)
      expect(run.reload.summary).to start_with("Ansible's check didn't finish (0 unreachable, 1 failed): a role that isn't installed yet")
      expect(change.reload.state).to eq("waiting_for_approval")

      change.update!(state: "failed", merge_sha: "c" * 40) # merged, not applied: Plan again checks main
      answer("recap", "")
      FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
      fake.join("files", file.path).write(file.content)
      change.plan_again!(actor: operator)
      again = Run.where(job_type: "service_propose").last
      described_class.perform_now(again.id)
      expect(again.reload.summary).to start_with("Ansible's check didn't finish (no recap)")
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "b" * 40, base_sha: nil, plan_hash: fingerprint(file.content)) # main, as the stand-in says

      recap(changed: 4)
      FileUtils.rm_rf(fake.join("files/tf-config")) # reverted on main since
      change.update!(state: "failed")
      change.plan_again!(actor: operator)
      described_class.perform_now(Run.where(job_type: "service_propose").last.id)
      expect(Run.where(job_type: "service_propose").last.summary).to eq("Ansible's check: 4 tasks would change.")
      expect(change.reload.plan_hash).to eq(fingerprint(""))
    end

    # CHANGE-PAGE: main's services file against the commit's, and what the check found, kept for the next check too.
    it "stores what changes against main's file, still against what main had once it's merged, and nothing when that isn't known" do
      FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible"))
      FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
      fake.join("files", file.path).write(Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: { "docker" => {} }, catalog:).content)
      recap(changed: 2)
      change = propose
      described_class.perform_now(Run.find_by!(job_type: "service_propose").id)
      facts = change.reload.plan_facts
      expect(facts).to include("complete" => false, "services_before" => { "docker" => {} }, "effects" => [ { "level" => "note", "text" => "2 things to change on stg-shadetree" } ])
      expect(facts["rows"].sole).to include("label" => "Installs", "value" => "PostgreSQL")
      expect(facts.to_json).not_to include("staging-database-password")

      check_again = lambda do
        change.update!(state: "failed", merge_sha: "c" * 40)
        change.plan_again!(actor: operator)
        described_class.perform_now(Run.where(job_type: "service_propose").last.id)
        change.reload
      end
      fake.join("files", file.path).write(file.content) # main has it now
      expect(check_again.call.plan_facts["rows"].sole).to include("value" => "PostgreSQL")
      expect(change.plan_facts["services_before"]).to eq("docker" => {})
      change.update_columns(plan_summary: nil)
      expect(check_again.call).to have_attributes(state: "waiting_for_approval", plan_summary: nil)

      change.update!(state: "rejected", merge_sha: nil)
      main = ChangeRequest.propose!(root: "legacy/shadetree", title: "Check and approve", kind: "services", actor: operator, files: [ { "services" => { "name" => "stg-shadetree", "services" => services, "main" => true } } ])
      described_class.perform_now(Run.where(job_type: "service_propose").last.id)
      expect(main.reload.plan_facts).to include("rows" => [], "effects" => [ { "level" => "note", "text" => "2 things to change on stg-shadetree" } ])
    end

    it "runs one Ansible run per instance at a time, whichever job runs it" do
      propose
      expect(described_class.ansible_key(Run.find_by!(job_type: "service_propose").id)).to eq("ansible:stg-shadetree")
    end

    it "refuses a services file main already has, and fails the change when VM access isn't set up" do
      FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
      fake.join("files", file.path).write(file.content)
      change = propose
      described_class.perform_now(Run.find_by!(job_type: "service_propose").id)
      expect(change.reload).to have_attributes(state: "failed", failure: "main already has these services for stg-shadetree: nothing to change")

      FileUtils.rm_rf(fake.join("files/tf-config"))
      Integration.for("vm_access").destroy!
      change = propose
      described_class.perform_now(Run.where(job_type: "service_propose").last.id)
      expect(change.reload).to have_attributes(state: "failed", failure: "Instance access (SSH) is not set up in Settings, Integrations")
    end
  end

  describe Runs::ServiceApplyJob do
    let!(:checks) { stub_ci(ci_passed) }
    let!(:merge) do
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
        .to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
    end

    before { answer("head", "c" * 40) } # main after the merge

    def waiting_change
      ChangeRequest.create!(root: "legacy/shadetree", title: "Services on stg-shadetree", kind: "services", state: "waiting_for_approval", plan_hash: fingerprint(file.content),
                            head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1",
                            files: [ { "services" => { "name" => "stg-shadetree", "services" => services } } ], **ChangeRequest.requested_by(operator))
    end

    def main_has(content)
      FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
      fake.join("files", file.path).write(content)
    end

    it "merges, applies with Ansible from main when its file is the approved one, then plans the project and checks the instance" do
      change = waiting_change
      main_has(file.content)
      recap(changed: 5)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      run = change.reload.apply_run
      expect(run.job_type).to eq("service_apply")
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", summary: "Applied: 5 tasks changed.")
      expect(change.reload).to have_attributes(state: "applied", merge_sha: "c" * 40)
      expect(merge).to have_been_made
      playbook = tool_calls("ansible-playbook").sole
      expect(playbook["args"]).not_to include("--check")
      expect(Run.where(job_type: "plan", root: "legacy/shadetree")).to exist
      expect(Run.where(job_type: "service_check", root: "legacy/shadetree").sole.parameters).to eq("tenant" => "legacy/shadetree", "instance" => "stg-shadetree")
    end

    it "waits for CI, parked, before the merge, and refuses one that failed (review of #253)" do
      stub_ci([ { status: "in_progress" } ], ci_passed)
      change = waiting_change
      main_has(file.content)
      recap(changed: 1)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      run = change.reload.apply_run
      expect(until_unparked(described_class, run)).to eq(1)
      expect(change.reload).to have_attributes(state: "applied", merge_sha: "c" * 40)
      expect(lines(run)).to include("Waiting for CI on pull request #42: Infra CI running and Console CI running.")

      # Another instance's services change, started earlier and still running, doesn't hold this one back: their Ansible
      # runs don't share a key. The same instance's does.
      elsewhere = Run.create!(job_type: "service_apply", parameters: { "tenant" => "legacy/shadetree", "change_request" => change.id }, root: "legacy/shadetree", state: "running",
                              **Run.starter_columns(operator))
      change.update_columns(target_path: "tf-config/projects/shadetree/instance_web.services.yml")
      stub_ci([ { status: "completed", conclusion: "failure" } ])
      other = waiting_change
      other.approve!(actor: operator, plan_hash: other.plan_hash)
      described_class.perform_now(other.reload.apply_run_id)
      expect(other.reload.failure).to start_with("Infra CI and Console CI failed")
      change.update_columns(target_path: other.target_path)
      other.reject!(actor: operator)
      other = waiting_change
      other.approve!(actor: operator, plan_hash: other.plan_hash)
      described_class.perform_now(other.reload.apply_run_id)
      expect(other.apply_run.reload).to be_parked # behind the same instance's earlier apply
      expect(lines(other.apply_run)).to eq([ "Waiting for #{elsewhere.title}, started earlier, to end first." ])
    end

    it "applies nothing when main's file isn't the approved one, and waits for approval again" do
      change = waiting_change
      main_has("# something else\n")
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      run = change.reload.apply_run
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "needs_approval")
      expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: fingerprint("# something else\n"), head_sha: "c" * 40)
      expect(tool_calls("ansible-playbook").sole["args"]).to include("--check") # checked again, never applied
      expect(run.summary).to eq("Main changed since the approved check. Ansible's check: nothing would change.")
    end

    it "checks again, applying nothing, when main's Ansible roles changed after the approved check (R152-1)" do
      change = waiting_change
      main_has(file.content)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      answer("head", "d" * 40) # main moved: its ansible/ tree is another
      run = change.reload.apply_run
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: fingerprint(file.content, tree: "d" * 40))
      expect(tool_calls("ansible-playbook").map { _1["args"].include?("--check") }).to eq([ true ])
      expect(change).to be_untouched # a check changes nothing
    end

    it "fails the merged change when Ansible doesn't finish, so Plan again can check main again" do
      change = waiting_change
      main_has(file.content)
      recap(unreachable: 1)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      run = change.reload.apply_run
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(state: "failed", failure: "Ansible didn't finish on stg-shadetree (1 unreachable, 0 failed)", merge_sha: "c" * 40, touched_at: be_present)
      expect(change.plan_again?).to be(true)

      answer("recap", "")
      change.update!(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: "c" * 40)
      again = Runs.start!(job_type: "service_apply", parameters: { tenant: "legacy/shadetree", change_request: change.id }, actor: operator)
      described_class.perform_now(again.id)
      expect(change.reload.failure).to eq("Ansible didn't finish on stg-shadetree (no recap)")
    end

    it "refuses a change with no approval, and logs when the follow-up plan can't start" do
      change = waiting_change
      main_has(file.content)
      change.update_columns(state: "applying", approved_plan_hash: "x")
      run = Runs.start!(job_type: "service_apply", parameters: { tenant: "legacy/shadetree", change_request: change.id }, actor: operator)
      change.update_columns(approved_head_sha: nil)
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(state: "failed", failure: "the change has no approval")

      change = ChangeRequest.find(waiting_change.id)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      allow(Runs).to receive(:refresh_plans!).and_raise(ActiveRecord::StatementInvalid, "boom")
      described_class.perform_now(change.reload.apply_run.id)
      expect(change.reload.state).to eq("applied")
      expect(lines(change.apply_run).last).to start_with("Couldn't start the plan and check that follow an apply (StatementInvalid)")
    end
  end
end
