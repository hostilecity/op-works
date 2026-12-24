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

  # A play that never got into the instance, as Ansible 2.22 prints it; ok: tasks that ran before.
  def never_in(said, ok: 0, kind: "UNREACHABLE!", host: "stg-shadetree-vm.hostilecity.net")
    unreachable = kind == "UNREACHABLE!" ? 1 : 0
    answer("recap", "TASK [Gathering Facts] ***\nfatal: [#{host}]: #{kind} => {\"changed\": false, \"msg\": \"Task failed: #{said}\"}\nPLAY RECAP ****\n" \
                    "#{host} : ok=#{ok} changed=0 unreachable=#{unreachable} failed=#{1 - unreachable} skipped=0")
  end

  def refused_key = never_in("Failed to connect to the host via ssh: engineer@web: Permission denied (publickey).")

  def propose = ChangeRequest.propose!(root: "legacy/shadetree", title: "Services on stg-shadetree", kind: "services", actor: operator,
                                       files: [ { "services" => { "name" => "stg-shadetree", "services" => services } } ])

  before do
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: ssh_key, actor: operator) }
    ServiceSecret.put!(name: "STG_DB_PASSWORD", value: "staging-database-password", actor: operator)
    FileUtils.mkdir_p(fake.join("files/ansible"))
    answer("inventory.json", { "_meta" => { "hostvars" => hostvars } }.to_json)
    recap
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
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

    # A check that never got in says nothing about what the apply would do.
    it "fails a change whose check never got into the instance, saying what to do, and checks the same pull request again once it can" do
      change = propose
      refused_key
      described_class.perform_now(Run.find_by!(job_type: "service_propose").id)
      expect(change.reload).to have_attributes(state: "failed", pr_number: 42, merge_sha: nil, replan_head_sha: "b" * 40, plan_again?: true, replan?: true, plan_hash: nil,
                                               failure: "Can't sign in to stg-shadetree: it doesn't have the console's SSH key, or has an earlier one. Add the key that Settings › Integrations › Instance access shows.")
      expect(change).to be_untouched
      expect(Run.where(job_type: "pull_close")).to be_empty

      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
        .to_return(status: 200, body: { state: "open", merged: false, mergeable: true, base: { ref: "main" }, head: { sha: "b" * 40, ref: change.branch, repo: { full_name: "hostilecity/op-works" } } }.to_json, headers: { "Content-Type" => "application/json" })
      again = lambda do
        expect(change.reload.plan_again!(actor: operator)).to be(true)
        described_class.perform_now(Run.where(job_type: "service_propose").last.id)
        change.reload
      end
      { "Failed to connect to the host via ssh: ssh: connect to host web port 22: Connection timed out" => "Can't reach stg-shadetree: check that it's on and that its address is right.",
        "Failed to connect to the host via ssh: @@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@ Permission denied" => "stg-shadetree's SSH host key changed. If you made it again, forget its old key first." }.each do |said, words|
        never_in(said)
        expect(again.call).to have_attributes(state: "failed", failure: words, replan?: true)
      end
      never_in("Missing sudo password", kind: "FAILED!")
      expect(again.call.failure).to eq("stg-shadetree asks for a password for sudo: let the console's user run sudo without one.")
      never_in("Failed to create temporary directory. stderr: mkdir: cannot create directory: No space left on device")
      expect(again.call.failure).to eq("stg-shadetree's disk is full: free some space on it.")
      never_in("Timeout (12s) waiting for privilege escalation prompt: ", ok: 4) # a later play's
      expect(again.call.failure).to start_with("stg-shadetree asks for a password for sudo")

      recap(changed: 3)
      expect(again.call).to have_attributes(state: "waiting_for_approval", head_sha: "b" * 40, replan_head_sha: nil, merge_sha: nil, plan_hash: be_present)
      expect(tool_calls("git", "push").size).to eq(1) # the same head, not another
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    end

    it "fails a merged change's check the same way, a removal's included, and checks main again once it can" do
      change = propose
      change.update!(state: "failed", merge_sha: "c" * 40, pr_number: 42, approved_at: Time.current, files: [ { "services" => { "name" => "stg-shadetree", "services" => {}, "uninstall" => [ "fleet_agent" ] } } ])
      again = lambda do
        FileUtils.rm_f(fake.join("calls"))
        change.plan_again!(actor: operator)
        described_class.perform_now(Run.where(job_type: "service_propose").last.id)
        change.reload
      end
      refused_key
      expect(again.call).to have_attributes(state: "failed", failure: start_with("Can't sign in to stg-shadetree"), plan_again?: true)
      expect(tool_calls("ansible-playbook").map { _1["args"].first }).to eq([ "fleet_agent_remove.yml" ]) # no second try to get in
      recap(changed: 1)
      expect(again.call).to have_attributes(state: "waiting_for_approval", merge_sha: "c" * 40)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    end

    # One put up for approval before a check like that failed its change.
    it "doesn't approve a change that waits on a check that never got in, and checks it again" do
      change = propose
      described_class.perform_now(Run.find_by!(job_type: "service_propose").id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", unreached_check: nil, recheck?: false)
      expect(change.plan_again!(actor: operator)).to be(false)
      change.plan_run.log_lines.where("text LIKE '% unreachable=%'").update_all(text: "stg-shadetree-vm.hostilecity.net : ok=0 changed=0 unreachable=1 failed=0")
      change.plan_run.log_lines.where(text: "PLAY RECAP ****").update_all(text: "fatal: [stg-shadetree-vm.hostilecity.net]: UNREACHABLE! => {\"msg\": \"Permission denied (publickey).\"}")
      expect(change.unreached_check).to start_with("Can't sign in to stg-shadetree")
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false)
      expect(change.plan_again!(actor: operator)).to be(true)
      expect(change.reload).to have_attributes(state: "proposing", replan_head_sha: "b" * 40)
      change.update_columns(state: "waiting_for_approval", merge_sha: "c" * 40, replan_head_sha: nil)
      expect(change.plan_again!(actor: operator)).to be(true)
      expect(change.reload).to have_attributes(state: "proposing", replan_head_sha: nil) # main has it
    end

    # A run whose worker stopped, or that was never queued, ends its change too (CHANGE-PR-CLEANUP).
    it "fails the change when its run is interrupted or never queued: a merged one can be checked again, another's pull request is closed" do
      change = propose
      change.update_columns(pr_number: 42)
      Run.find_by!(job_type: "service_propose").update_columns(state: "running", heartbeat_at: 1.hour.ago)
      expect(Runs.recover_interrupted!).to eq(1)
      expect(change.reload).to have_attributes(state: "failed", failure: start_with("Interrupted:"), plan_again?: false)
      expect(Run.where(job_type: "pull_close").count).to eq(1)
      change = propose
      Run.where(job_type: "service_propose").last.update_columns(state: "queued", queued_job_id: nil, created_at: 1.hour.ago)
      Run.where(job_type: "pull_close").delete_all
      Runs.recover_interrupted!
      expect(change.reload).to have_attributes(state: "failed", failure: start_with("Not queued:"))
      { "service_propose" => "proposing", "service_apply" => "applying" }.each do |type, state|
        change.update_columns(state:, merge_sha: "c" * 40, pr_number: 42, failure: nil, approved_plan_hash: "p" * 64, approved_head_sha: "b" * 40, plan_hash: "p" * 64)
        Run.create!(job_type: type, state: "running", heartbeat_at: 1.hour.ago, root: change.root, parameters: { "tenant" => change.root, "change_request" => change.id }, **Run.starter_columns(operator))
        Runs.recover_interrupted!
        expect(change.reload).to have_attributes(state: "failed", plan_again?: true)
      end
      # An apply that put a new check up for approval, whose worker then died, after that was approved.
      change.update_columns(state: "applying", failure: nil)
      stale, newer = [ 1.hour.ago, Time.current ].map do |beat|
        Run.create!(job_type: "service_apply", state: "running", heartbeat_at: beat, root: change.root, parameters: { "tenant" => change.root, "change_request" => change.id }, **Run.starter_columns(operator))
      end
      expect(Runs.recover_interrupted!).to eq(1)
      expect([ stale.reload.state, newer.reload.state, change.reload.state ]).to eq(%w[failed running applying])
    end

    # The last service removed: playbook.yml has no play for the instance, so Ansible skips them all.
    it "takes a playbook with no play for the instance as finished only when its services file lists nothing" do
      answer("recap", "\nPLAY [Docker] ***\nskipping: no hosts matched\n\nPLAY RECAP ***")
      change = propose
      described_class.perform_now(Run.find_by!(job_type: "service_propose").id)
      expect(change.reload.plan_run.summary).to start_with("Ansible's check didn't finish (no recap)") # it lists services
      change.update!(state: "failed", merge_sha: "c" * 40)
      change.plan_again!(actor: operator) # main has no such file
      described_class.perform_now(Run.where(job_type: "service_propose").last.id)
      expect(change.reload.plan_run.summary).to eq("Ansible's check: nothing would change.")
    end

    it "ignores only ansible-core's own warning about DSA in the worker's Ansible commands" do
      propose
      described_class.perform_now(Run.find_by!(job_type: "service_propose").id)
      expect((tool_calls("ansible-inventory") + tool_calls("ansible-playbook")).map { _1["env"]["PYTHONWARNINGS"] }).to eq([ "ignore:DSA is deprecated" ] * 2)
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

    # One opened before the console refused it, or a file that main got another way: Check and approve applies main as it is,
    # whether or not the server has it already.
    it "opens nothing that would take away the console's own database, and checks main's file for it too" do
      services["backup_agent"] = { "method" => "pgbackrest", "databases" => %w[shadetree_staging], "at" => "02:00" }
      change = propose
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      words = "stg-shadetree runs this console: pgBackRest would restart the database it uses. Nothing was applied"
      described_class.perform_now(Run.find_by!(job_type: "service_propose").id)
      expect(change.reload).to have_attributes(state: "failed", failure: words, pr_number: nil)
      expect(fake.join("calls")).not_to exist

      FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
      check_main = lambda do |recorded:|
        fake.join("files", file.path).write(Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services:, catalog:).content)
        InstanceService.find_or_initialize_by(tenant: "legacy/shadetree", name: "stg-shadetree").update!(state: "generated", services: recorded, commit_sha: main_sha, synced_at: Time.current)
        main = ChangeRequest.propose!(root: "legacy/shadetree", title: "Check and approve", kind: "services", actor: operator, files: [ { "services" => { "name" => "stg-shadetree", "services" => {}, "main" => true } } ])
        described_class.perform_now(Run.where(job_type: "service_propose").last.id)
        main.reload
      end
      expect(check_main.(recorded: services).failure).to eq(words) # main has it, and nothing would change on main
      expect(tool_calls("ansible-playbook")).to be_empty
      services.delete("backup_agent")
      expect(check_main.(recorded: services).failure).to eq("stg-shadetree runs this console: its PostgreSQL stays on the kamal network, where the console reaches it. Nothing was applied")
      expect(tool_calls("ansible-playbook")).to be_empty
      InstanceService.delete_all
      services["postgres"] = services["postgres"].merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.9.0/24")
      expect(check_main.(recorded: services).failure).to be_nil
      expect(tool_calls("ansible-playbook").sole["args"]).to include("--check", "--skip-tags", "docker,postgres")
    end

    it "takes a daily pg_dump there, says what stays as it is, and refuses a change of PostgreSQL itself, which it would never apply" do
      services["postgres"] = services["postgres"].merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.9.0/24")
      FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
      fake.join("files", file.path).write(Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: services.deep_dup, catalog:).content)
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      services["postgres"] = services["postgres"].merge("app_databases" => %w[another])
      change = propose
      described_class.perform_now(Run.where(job_type: "service_propose").last.id)
      expect(change.reload).to have_attributes(state: "failed", failure: "stg-shadetree runs this console: change its Docker and PostgreSQL by hand. Nothing was applied", pr_number: nil)
      expect(tool_calls("ansible-playbook")).to be_empty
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
      expect(playbook["args"].join(" ")).not_to include("skip-tags", "backup_agent_keep_postgres") # only on the console's own instance
      expect(Run.where(job_type: "plan", root: "legacy/shadetree")).to exist
      expect(Run.where(job_type: "service_check", root: "legacy/shadetree").sole.parameters).to eq("tenant" => "legacy/shadetree", "instance" => "stg-shadetree")
    end

    # Its containers could take the volume again (VOLUME-DELETE-ATTACHED).
    it "neither merges nor applies on an instance a volume is being detached from" do
      change = waiting_change
      main_has(file.content)
      detach = ChangeRequest.new(kind: "volume_detach", root: "legacy/shadetree", volume_path: "volumes/stg-shadetree/logs.vmdk")
      allow(detach).to receive_messages(id: 81, instance_name: "stg-shadetree")
      allow(ChangeRequest).to receive(:detaching_on).with("legacy/shadetree", "stg-shadetree").and_return(detach)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      described_class.perform_now(change.reload.apply_run.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: "Finish detaching logs from stg-shadetree first (change #81); nothing was merged")
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      change.update_columns(merge_sha: "c" * 40, merged_at: Time.current)
      described_class.perform_now(change.reload.apply_run.id)
      expect(change.reload).to have_attributes(state: "failed", failure: "Finish detaching logs from stg-shadetree first (change #81)")
      expect(merge).not_to have_been_requested
      expect(fake.join("calls")).not_to exist # no tool ran at all
    end

    it "neither merges nor applies what would take away the console's own database, and applies the rest there" do
      services["backup_agent"] = { "method" => "pgbackrest", "databases" => %w[shadetree_staging], "at" => "02:00" }
      change = waiting_change
      main_has(file.content)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      described_class.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "stg-shadetree runs this console: pgBackRest would restart the database it uses. Nothing was applied")
      expect(merge).not_to have_been_made
      expect(fake.join("calls")).not_to exist

      # Merged already, with nothing that says what main had before: judged by what it has.
      services["backup_agent"] = { "method" => "pg_dump", "databases" => %w[shadetree_staging], "interval" => "daily", "at" => "02:00" }
      again = lambda do |on_main = services|
        main_has(Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: on_main, catalog:).content)
        ChangeRequest.where(kind: "services").delete_all
        merged = waiting_change
        merged.update!(merge_sha: "c" * 40, plan_summary: nil, plan_hash: fingerprint(fake.join("files", file.path).read))
        merged.approve!(actor: operator, plan_hash: merged.plan_hash)
        described_class.perform_now(merged.reload.apply_run_id)
        merged.reload
      end
      expect(again.call.failure).to eq("stg-shadetree runs this console: its PostgreSQL stays on the kamal network, where the console reaches it. Nothing was applied")
      services["postgres"] = services["postgres"].merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.9.0/24")
      # And by main's own file, whatever the change does.
      expect(again.(services.merge("backup_agent" => { "method" => "pgbackrest", "databases" => %w[shadetree_staging], "at" => "02:00" })).failure).to include("pgBackRest would restart")
      expect(tool_calls("ansible-playbook")).to be_empty

      recap(changed: 1)
      expect(again.call).to have_attributes(state: "applied", failure: nil) # daily pg_dump, on Kamal's network
      # Without the two roles that could restart what the worker is using, whatever they are on main.
      applied = tool_calls("ansible-playbook").sole["args"]
      expect(applied).to include("--skip-tags", "docker,postgres", { backup_agent_keep_postgres: true }.to_json)
      expect(applied).not_to include("--check")
    end

    # Moved by hand (the console's move runbook) while config/console.yml still names its old tenant.
    it "knows the console's own instance after its move by hand, until config/console.yml says so" do
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "legacy/platform", name: "stg-shadetree" }))
      services["backup_agent"] = { "method" => "pgbackrest", "databases" => %w[shadetree_staging], "at" => "02:00" }
      instance = Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true)
      change = waiting_change
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::MOVE_RECORDED_BY_HAND, target: instance)
      described_class.perform_now(change.reload.apply_run_id)
      expect(change.reload.failure).to start_with("stg-shadetree runs this console: pgBackRest")
      expect(merge).not_to have_been_made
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

    it "merges nothing when a public hostname it adds is an instance's by now (HOSTNAME-FIELD)" do
      change = waiting_change
      allow(HostnameUse).to receive(:refusal).with(change).and_return("app.example.net is web's DNS name")
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      described_class.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: "app.example.net is web's DNS name: nothing was merged. Reject this change, then ask for it with another name")
      expect(merge).not_to have_been_made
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
      expect(change.reload).to have_attributes(state: "failed", failure: "Can't reach stg-shadetree: check that it's on and that its address is right.", merge_sha: "c" * 40, touched_at: be_present)
      expect(change.plan_again?).to be(true)

      answer("recap", "")
      change.update!(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: "c" * 40)
      again = Runs.start!(job_type: "service_apply", parameters: { tenant: "legacy/shadetree", change_request: change.id }, actor: operator)
      described_class.perform_now(again.id)
      expect(change.reload.failure).to eq("Ansible didn't finish on stg-shadetree (no recap)")
    end

    it "says nothing was changed when the apply never got into the instance, whichever play tried, and applies once it can" do
      [ nil, [ "fleet_agent" ] ].each do |uninstall|
        change = waiting_change
        change.update!(files: [ { "services" => { "name" => "stg-shadetree", "services" => services, "uninstall" => uninstall }.compact } ])
        main_has(file.content)
        refused_key
        change.approve!(actor: operator, plan_hash: change.plan_hash)
        described_class.perform_now(change.reload.apply_run_id)
        expect(change.reload).to have_attributes(state: "failed", merge_sha: "c" * 40, touched_at: nil, untouched?: true, plan_again?: true, failure: start_with("Can't sign in to stg-shadetree"))
        change.update_columns(state: "rejected")
      end
      # Something ran there before the connection was lost: that isn't nothing.
      change = waiting_change
      never_in("Failed to connect to the host via ssh: Connection reset by peer", ok: 7)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      described_class.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "failed", failure: start_with("Can't reach stg-shadetree"), untouched?: false)

      recap
      change.plan_again!(actor: operator)
      Runs::ServiceProposeJob.perform_now(Run.where(job_type: "service_propose").last.id)
      expect(change.reload.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      described_class.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("applied")
    end

    it "fails, not asking for approval, when main changed and the new check never got in" do
      change = waiting_change
      main_has("# something else\n")
      refused_key
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      described_class.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "failed", failure: start_with("Can't sign in to stg-shadetree"), untouched?: true, plan_again?: true)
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
