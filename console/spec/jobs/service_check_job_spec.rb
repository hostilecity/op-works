require "rails_helper"

# The Ansible check of one instance (P4-INSTALL, FR-4.2, AC-4.2) against stand-ins for git, ansible-inventory and
# ansible-playbook on the tool path, which record what they were given and answer as told. No VM is reached.
RSpec.describe Runs::ServiceCheckJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:known_hosts) { workspaces.join("ssh/known_hosts") }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:hostvars) do
    { "stg-shadetree-vm.hostilecity.net" => { "instance_tenant" => "legacy/shadetree", "instance_name" => "stg-shadetree", "postgres_app_password" => "{{ lookup('env', 'STG_DB_PASSWORD') }}" },
      "shadetree-vm.hostilecity.net" => { "instance_tenant" => "legacy/shadetree", "instance_name" => "shadetree" } }
  end

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  def recap(changed: 0, unreachable: 0, failed: 0)
    fake.join("recap").write("stg-shadetree-vm.hostilecity.net : ok=9    changed=#{changed}    unreachable=#{unreachable}    failed=#{failed}    skipped=2    rescued=0    ignored=0")
  end

  before do
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    ServiceSecret.put!(name: "STG_DB_PASSWORD", value: "staging-database-password", actor: operator)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    recap
    record = %(ruby --disable-gems -rjson -e 'vars = ARGV.find { _1.start_with?("@") }&.delete_prefix("@"); File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h, key: (File.read(ENV["ANSIBLE_PRIVATE_KEY_FILE"]) rescue nil), key_mode: (File.stat(ENV["ANSIBLE_PRIVATE_KEY_FILE"]).mode & 0o777 rescue nil), vars: (JSON.parse(File.read(vars)) if vars), vars_mode: (File.stat(vars).mode & 0o777 if vars) }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => <<~PLAY }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" && echo "Cloning into '$8'..." ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      echo "TASK [postgres : Set the app user's password] changed, password=staging-database-password"
      echo "PLAY RECAP *********************************************************************"
      cat "#{fake}/recap"
      exit "$(cat "#{fake}/exit" 2>/dev/null || echo 0)"
    PLAY
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("Runs::ServiceCheckJob::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("Runs::ServiceCheckJob::KNOWN_HOSTS", -> { known_hosts })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  def check(name = "stg-shadetree") = Runs.check_services!(tenant: "legacy/shadetree", name:, actor: operator)

  it "checks the instance's host from main with --check, the connection as extra variables and its secrets only in the environment" do
    run = check
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: "a" * 40, summary: "In sync: nothing would change.")
    expect(ServiceCheck.last).to have_attributes(tenant: "legacy/shadetree", name: "stg-shadetree", run:, state: "in_sync", changed_tasks: 0, commit_sha: "a" * 40)

    _clone, _rev, inventory, playbook = calls
    expect(inventory["args"]).to eq(%w[--list])
    vars_file = playbook["args"][4]
    expect(playbook["args"]).to eq([ "playbook.yml", "--limit", "stg-shadetree-vm.hostilecity.net", "--extra-vars", vars_file, "--check" ]) # no --diff (R149-5)
    expect(vars_file).to start_with("@").and end_with("/ssh/connection.json")
    expect(playbook["vars"]).to include("ansible_user" => "engineer", "ansible_port" => 22, "ansible_ssh_common_args" => "", "ansible_ssh_extra_args" => "",
                                        "ansible_ssh_host_key_checking" => true, "ansible_connection" => "ssh")
    expect(playbook["vars"]["ansible_ssh_private_key_file"]).to eq(playbook["env"]["ANSIBLE_PRIVATE_KEY_FILE"])
    expect(playbook["vars"]["ansible_ssh_args"]).to include("UserKnownHostsFile=#{known_hosts}", "StrictHostKeyChecking=accept-new", "IdentitiesOnly=yes", "/cm-%C")
    expect(playbook["vars_mode"]).to eq(0o600)
    expect(playbook["dir"]).to end_with("/repo/ansible")
    expect(playbook["env"]).to include("STG_DB_PASSWORD" => "staging-database-password", "ANSIBLE_REMOTE_USER" => "engineer", "ANSIBLE_HOST_KEY_CHECKING" => "True", "ANSIBLE_DISPLAY_OK_HOSTS" => "False",
                                           "ANSIBLE_COLLECTIONS_PATH" => Runs::AnsibleWork::COLLECTIONS_PATH, "ANSIBLE_COLLECTIONS_SCAN_SYS_PATH" => "False")
    expect([ playbook["key"], playbook["key_mode"] ]).to eq([ "#{ssh_key}\n", 0o600 ])
    expect(playbook["env"].keys).not_to include("GIT_CONFIG_VALUE_0") # GitHub's token is for git alone
    expect(known_hosts).to be_file
    log = lines(run).join("\n")
    expect(log).not_to include("staging-database-password", ssh_key.lines[1].strip)
    expect(workspaces.join("runs").children).to be_empty # the key went with the workspace
  end

  # Whatever the docker and postgres roles have become on main (Runs::AnsibleWork#playbook).
  describe "on the console's own instance" do
    before { allow(MoveRequest).to receive(:console_vm?).and_return(true) }

    def plays = calls.select { _1["tool"] == "ansible-playbook" }.map { _1["args"] }

    def checked = check.tap { described_class.perform_now(_1.id) }.reload

    it "checks what the console applies, then Docker and PostgreSQL apart, whose drift it says but doesn't count" do
      recap(changed: 2)
      fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub(%(cat "#{fake}/recap"), %{case "$*" in *--skip-tags*) sed 's/changed=2/changed=0/' "#{fake}/recap" ;; *) cat "#{fake}/recap" ;; esac}))
      expect(checked.summary).to eq("In sync: nothing would change. Its Docker and PostgreSQL differ from main in 2 tasks: change them by hand.")
      expect(ServiceCheck.last).to have_attributes(state: "in_sync", changed_tasks: 0)
      first, second = plays
      expect(first).to include("--skip-tags", "docker,postgres", { backup_agent_keep_postgres: true }.to_json, "--check")
      expect(first).not_to include("--tags")
      expect(second).to include("--tags", "docker,postgres", "--check")
      expect(second).not_to include("--skip-tags")
    end

    it "says nothing of them when they are as on main, and when they can't be checked, so" do
      expect(checked.summary).to eq("In sync: nothing would change.")
      fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub(%(cat "#{fake}/recap"), %{case "$*" in *--skip-tags*) cat "#{fake}/recap" ;; esac}))
      expect(checked.summary).to eq("In sync: nothing would change. Its Docker and PostgreSQL couldn't be checked.")
    end

    it "never applies them" do
      expect { described_class.new.send(:playbook, nil, nil, "h", {}, check: false, kept: true) }.to raise_error(ArgumentError)
    end
  end

  # The runs that follow a new instance's first install, each through ansible_host: its name may not be known yet.
  describe "a new instance, in a zone of its own" do
    let(:host) { "web-vm.example.org" }
    let(:hostvars) { { host => { "instance_tenant" => "shop", "instance_name" => "web" } } }
    let(:guest) { instance_double(VsphereGuestinfo, ipv4: "10.27.192.3") }
    let(:write) do
      { "name" => "web", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.org",
        "image_ovf" => "/rails/storage/images/d.ova", "disk_label" => "disk0" }
    end
    let!(:created) do
      new_tenant!("shop", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
      ChangeRequest.create!(root: "shop", title: "Request web", kind: "request", state: "applied", merged_at: 20.minutes.ago, files: [ { "write" => write } ], **ChangeRequest.requested_by(operator))
    end

    before do
      Instance.create!(tenant: "shop", name: "web", address: "module.web", in_git: true, in_state: true)
      save("vsphere", { server: "esxi.lan", user: "svc-console" }, "vsphere-#{'p' * 20}")
      allow(VsphereGuestinfo).to receive(:new).and_return(guest)
      fake.join("recap").write("#{host} : ok=9 changed=0 unreachable=0 failed=0 skipped=2")
    end

    def checked
      run = Runs.check_services!(tenant: "shop", name: "web", actor: operator)
      described_class.perform_now(run.id)
      [ calls.last["vars"], lines(run).join("\n"), run.reload.state ]
    end

    it "is reached at the address its guest tools report, its key under its own name" do
      vars, log, = checked
      expect(vars).to include("ansible_host" => "10.27.192.3")
      expect(vars["ansible_ssh_args"]).to include("-o HostKeyAlias=web-vm.example.org")
      expect(log).to include("web is new: connecting to web-vm.example.org at 10.27.192.3")
    end

    it "goes by name when the address is another network's, missing or unreadable, never showing vSphere's password" do
      [ "10.27.192.200", nil ].each do |address|
        allow(guest).to receive(:ipv4).and_return(address)
        vars, log, state = checked
        expect(vars).not_to have_key("ansible_host")
        expect(log).to include("its guest tools report no address on its tenant's network: connecting by name.")
        expect(state).to eq("succeeded")
      end
      allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "refused vsphere-#{'p' * 20}")
      vars, log, = checked
      expect(vars).not_to have_key("ansible_host")
      expect(log).to include("its address couldn't be read over the vSphere API (refused [vsphere_password])")
      expect(log).not_to include("p" * 20)
    end

    # VM names are unique across tenants, but a retired one's may be used again in another.
    it "goes by name for an instance that another tenant's new one shares its name with" do
      new_tenant!("lab", posture: "protected", vlan_id: 2702, subnet: "10.27.192.16/28", state: "ready", interface_identifier: "opt10", root_written: true)
      created.update_columns(root: "lab", target_path: "tf-config/tenants/lab/instance_web.tf")
      expect(checked.first).not_to have_key("ansible_host")
      expect(guest).not_to have_received(:ipv4)
      created.update_columns(root: "shop", target_path: "tf-config/tenants/shop/instance_web.tf")
      expect(checked.first).to include("ansible_host" => "10.27.192.3")
    end

    it "goes by name when the inventory's name isn't its own, once it isn't new, or without vSphere" do
      created.update!(files: [ { "write" => write.merge("dns_zone" => "example.net") } ])
      vars, log, = checked
      expect(vars).not_to have_key("ansible_host")
      expect(log).to include("the inventory's name for it (web-vm.example.org) isn't its own: connecting by that name.")
      created.update!(files: [ { "write" => write } ], merged_at: 3.hours.ago)
      expect(checked.first).not_to have_key("ansible_host")
      created.update!(merged_at: 1.minute.ago)
      Integration.where(provider: "vsphere").delete_all
      expect(checked.first).not_to have_key("ansible_host")
      expect(guest).not_to have_received(:ipv4)
    end
  end

  describe "a host with backup_agent (P5-AGENT, ADR 0018)" do
    def backup(method)
      vars = hostvars.deep_dup
      vars["stg-shadetree-vm.hostilecity.net"].merge!("backup_agent_method" => method, "backup_agent_databases" => [ "shadetree_staging" ])
      fake.join("inventory.json").write({ "_meta" => { "hostvars" => vars } }.to_json)
    end

    def run_check
      run = check
      described_class.perform_now(run.id)
      run.reload
    end

    before { save("backup_bucket", { bucket: "op-works-backups" }, BackupBundle.credential) }

    it "gives a pg_dump host the bucket, the age recipient and the create-only key, and nothing else" do
      backup("pg_dump")
      run = run_check
      env = calls.last["env"]
      expect(env).to include("OP_WORKS_BACKUP_BUCKET" => "op-works-backups", "OP_WORKS_BACKUP_WRITER_KEY" => BackupBundle.key("writer").to_json,
                             "OP_WORKS_AGE_RECIPIENT" => Integrations::BackupBucket.recipient(BackupBundle.identity))
      expect(env.keys).not_to include("OP_WORKS_BACKUP_PGBACKREST_KEY", "OP_WORKS_PGBACKREST_PASSPHRASE")
      expect(run.state).to eq("succeeded")
    end

    it "gives a pgBackRest host its key and the instance's passphrase instead of the writer's" do
      backup("pgbackrest")
      run_check
      env = calls.last["env"]
      expect(env).to include("OP_WORKS_BACKUP_PGBACKREST_KEY" => BackupBundle.key("pgbackrest").to_json,
                             "OP_WORKS_PGBACKREST_PASSPHRASE" => Integrations::BackupBucket.passphrase(BackupBundle.identity, "stg-shadetree"))
      expect(env.keys).not_to include("OP_WORKS_BACKUP_WRITER_KEY")
    end

    it "masks what the bucket's keys and passphrase look like in the log" do
      backup("pgbackrest")
      passphrase = Integrations::BackupBucket.passphrase(BackupBundle.identity, "stg-shadetree")
      fake.join("recap").write("leak #{passphrase} #{BackupBundle.rsa('pgbackrest').to_pem.lines[3].strip}\nstg-shadetree-vm.hostilecity.net : ok=1 changed=0 unreachable=0 failed=0")
      run = run_check
      expect(lines(run).join("\n")).to include("leak [pgbackrest_passphrase] [backup_bucket_pgbackrest]")
    end

    it "refuses before Ansible runs when the Backup bucket isn't set up, can't be opened or can't be used" do
      backup("pg_dump")
      Integration.for("backup_bucket").destroy!
      expect(lines(run_check).last).to eq("Failed: backup_agent needs the Backup bucket: set it up in Settings, Integrations")

      save("backup_bucket", { bucket: "op-works-backups" }, BackupBundle.credential)
      Integration.for("backup_bucket").update_columns(credential_box: "garbage")
      expect(lines(run_check).last).to eq("Failed: the Backup bucket's keys can't be opened by this worker: save them again in Settings, Integrations")

      save("backup_bucket", { bucket: "op-works-backups" }, BackupBundle.credential)
      allow(Integrations::BackupBucket).to receive(:recipient).and_raise(Integrations::BackupBucket::Unreadable, "age-keygen isn't installed on this worker")
      expect(lines(run_check).last).to eq("Failed: the Backup bucket can't be used: age-keygen isn't installed on this worker. Test it in Settings, Integrations")
      expect(calls.map { _1["tool"] }).not_to include("ansible-playbook")
    end
  end

  it "records drift and changes nothing" do
    recap(changed: 3)
    run = check
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", summary: "Drifted: 3 tasks would change. Nothing was changed.")
    expect(ServiceCheck.last).to have_attributes(state: "drifted", changed_tasks: 3)
  end

  # The recap ends the log: on a long one, it is read from the last lines, not the first (SERVICES-MARKETPLACE review).
  it "reads the recap at the end of a log longer than 50 lines" do
    fake.join("recap").write("#{(1..80).map { "TASK [docker : Step #{_1}] ok" }.join("\n")}\nPLAY RECAP\nstg-shadetree-vm.hostilecity.net : ok=90    changed=2    unreachable=0    failed=0")
    run = check
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", summary: "Drifted: 2 tasks would change. Nothing was changed.")
  end

  it "fails, and records a failed check, when the host is unreachable or a task fails" do
    recap(unreachable: 1)
    fake.join("exit").write("4")
    run = check
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "check_failed")
    expect(lines(run).last).to eq("Failed: The check didn't finish: 1 unreachable, 0 failed.")
    expect(ServiceCheck.last).to have_attributes(state: "failed", changed_tasks: nil)
  end

  it "fails when Ansible leaves no recap" do
    fake.join("recap").write("")
    run = check
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: The check didn't finish: Ansible left no recap in the log.")
    expect(ServiceCheck.last.state).to eq("failed")
  end

  it "refuses an instance the inventory doesn't have, and a secret that isn't set, before Ansible runs" do
    run = check("ghost")
    described_class.perform_now(run.id)
    expect([ run.reload.state, lines(run).last ]).to eq([ "failed", "Failed: the inventory has no host for ghost in shadetree (Legacy)" ])

    ServiceSecret.find_by!(name: "STG_DB_PASSWORD").destroy!
    run = check
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: STG_DB_PASSWORD isn't set in Settings, Service secrets")
    expect(calls.map { _1["tool"] }).not_to include("ansible-playbook")
    expect(ServiceCheck.where(state: "failed").count).to eq(2)
  end

  it "fails on an inventory that isn't JSON, and on a secret this worker can't open" do
    fake.join("inventory.json").write("not json")
    run = check
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: ansible-inventory gave no inventory")

    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    ServiceSecret.find_by!(name: "STG_DB_PASSWORD").update_columns(box: "garbage")
    run = check
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: a service secret can't be opened by this worker: set it again in Settings, Service secrets")
  end

  it "refuses an inventory that steers the connection, and a secret named like the worker's own settings" do
    hostvars["stg-shadetree-vm.hostilecity.net"]["ansible_host"] = "attacker.example"
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    run = check
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: the inventory sets ansible_host for stg-shadetree: where Ansible connects is the worker's to say")

    hostvars["stg-shadetree-vm.hostilecity.net"].delete("ansible_host")
    hostvars["stg-shadetree-vm.hostilecity.net"]["postgres_app_password"] = "{{ lookup('env', 'ANSIBLE_SSH_ARGS') }}"
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    run = check
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: ANSIBLE_SSH_ARGS can't be a service secret's name: it would steer the run")
    expect(calls.map { _1["tool"] }).not_to include("ansible-playbook")
  end

  it "records a failed check when the run stops on an unexpected error" do
    allow(ServiceSecret).to receive(:where).and_raise(ActiveRecord::StatementInvalid, "boom")
    run = check
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(ServiceCheck.last).to have_attributes(run:, state: "failed")
  end

  it "needs VM access set up" do
    Integration.for("vm_access").destroy!
    run = check
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: Instance access (SSH) is not set up in Settings, Integrations")
  end

  it "starts one check per instance at a time" do
    first = check
    expect(check).to be_nil
    first.update_columns(state: "succeeded")
    expect(check).to be_a(Run)
  end
end
