require "rails_helper"

# A requested VM's first install of its services (SERVICES-MARKETPLACE) against stand-ins for git, ansible-inventory and
# ansible-playbook on the tool path, which record what they were given and answer as told. No VM is reached.
RSpec.describe Runs::ServiceInstallJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:host) { "web-vm.example.net" }
  let(:vsphere_password) { "vsphere-#{'p' * 20}" }
  let(:guest) { instance_double(VsphereGuestinfo, ipv4: "10.27.192.3") }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  # The connection the last ansible-playbook was given.
  def connection = JSON.parse(fake.join("connection.json").read)

  # The recap each ansible-playbook prints, in order: first_boot.yml's, then playbook.yml's.
  def recaps(*lines) = lines.each_with_index { |line, index| fake.join("recap#{index}").write(line ? "#{host} : ok=3    changed=#{line[:changed] || 0}    unreachable=#{line[:unreachable] || 0}    failed=#{line[:failed] || 0}    skipped=0" : "") }

  let(:approved) { Runs::ServicesPlan.for("", "a" * 40, nil).fingerprint } # the clone has no services file; git's tree is a's
  let(:change) do
    write = { "name" => "web", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
              "image_ovf" => "/rails/storage/images/d.ova", "disk_label" => "disk0" }
    ChangeRequest.create!(root: "fleet", title: "Request web", kind: "request", state: "applied", services_plan_hash: approved, **ChangeRequest.requested_by(operator),
                          files: [ { "write" => write }, { "services" => { "name" => "web", "services" => { "docker" => {} } } } ])
  end

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    save("vsphere", { server: "esxi.lan", user: "svc-console" }, vsphere_password)
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { host => { "instance_tenant" => "fleet", "instance_name" => "web" } } } }.to_json)
    recaps({}, { changed: 12 })
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => <<~PLAY }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" && echo "Cloning into '$8'..." ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      n="$(cat "#{fake}/count" 2>/dev/null || echo 0)"; echo $((n + 1)) > "#{fake}/count"
      for a; do case "$a" in @*) cp "${a#@}" "#{fake}/connection.json" ;; esac; done
      echo "PLAY RECAP *********************************************************************"
      cat "#{fake}/recap$n"
    PLAY
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("Runs::ServiceInstallJob::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("Runs::ServiceInstallJob::KNOWN_HOSTS", -> { workspaces.join("ssh/known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  def install = Runs.install_services!(change:, actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload

  it "waits for the VM's first boot, installs its services from main, then checks them" do
    run = install
    expect(run).to have_attributes(state: "succeeded", commit_sha: "a" * 40, summary: "Installed: 12 tasks changed.")
    expect(run.parameters).to eq("tenant" => "fleet", "change_request" => change.id)
    first, second = calls.select { _1["tool"] == "ansible-playbook" }
    expect(first["args"].first(3)).to eq([ "first_boot.yml", "--limit", host ])
    expect(second["args"].first(3)).to eq([ "playbook.yml", "--limit", host ])
    expect(second["args"]).not_to include("--check")
    expect(run.log_lines.pluck(:text)).to include("Installed web's services from aaaaaaa: 12 tasks changed.")
    expect(Run.last).to have_attributes(job_type: "service_check", parameters: { "tenant" => "fleet", "instance" => "web" })
    # At the address its guest tools report, as its name may not be known yet, with its key pinned under its name.
    expect(connection).to include("ansible_host" => "10.27.192.3")
    expect(connection["ansible_ssh_args"]).to include("-o HostKeyAlias=#{host}", "-o StrictHostKeyChecking=accept-new", "-o UserKnownHostsFile=#{workspaces.join('ssh/known_hosts')}")
    expect(run.log_lines.pluck(:text)).to include("Connecting to #{host} at 10.27.192.3, the address its guest tools report.")
  end

  # The Services tab still offers Retry after its DNS name alone was changed: the install is the same one (review of #452).
  it "is tried again under the DNS name main gives the instance now, a request's and a rebuild's" do
    id = next_change_id
    rebuild = ChangeRequest.create!(id:, root: "fleet", title: "Rebuild web", kind: "rebuild", state: "applied", services_plan_hash: approved, merged_at: 2.hours.ago, merge_sha: "c" * 40,
                                    files: [ { "write" => change.files.first["write"].merge("rebuild" => id.to_s) } ], **ChangeRequest.requested_by(operator))
    change.update!(merged_at: 3.hours.ago, merge_sha: "b" * 40)
    renamed = ChangeRequest.new(root: "fleet", title: "Change web's DNS name", kind: "rename", renamed_from: "web", state: "applied", target_path: change.target_path, merged_at: 1.hour.ago, merge_sha: "d" * 40,
                                rename_facts: { "dns" => [ host, "store.example.net" ] }, files: [ { "write" => change.files.first["write"].merge("dns_name" => "store") } ], **ChangeRequest.requested_by(operator))
    renamed.save!(validate: false) # only its file and names count here
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "store.example.net" => { "instance_tenant" => "fleet", "instance_name" => "web" } } } }.to_json)
    [ change, rebuild ].each do |of|
      fake.join("count").write("0")
      2.times { |i| fake.join("recap#{i}").write("store.example.net : ok=3    changed=0    unreachable=0    failed=0    skipped=0") }
      run = Runs.install_services!(change: of, actor: operator).tap { described_class.perform_now(_1.id) }.reload
      expect(run.state).to eq("succeeded"), run.log_lines.pluck(:text).last
      expect(connection["ansible_ssh_args"]).to include("-o HostKeyAlias=store.example.net", "-o StrictHostKeyChecking=yes") # its key moved there, or nothing gets in
    end
    # The name it had is no longer its own.
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { host => { "instance_tenant" => "fleet", "instance_name" => "web" } } } }.to_json)
    expect(install.log_lines.pluck(:text)).to include("Failed: main's file calls web #{host}, but change ##{renamed.id} named it store.example.net: nothing was installed. Put that name back in the file on GitHub, then Retry")
  end

  # Merged, its key not moved yet: under the new name nothing is pinned, so any key would be taken, and the secrets sent.
  it "connects to nothing while a change of its DNS name is unfinished, though its key is pinned under the old one" do
    workspaces.join("ssh").mkpath
    known = workspaces.join("ssh/known_hosts").tap { _1.write("#{host} ssh-ed25519 AAAAC3Nzold\n") }
    renamed = ChangeRequest.new(root: "fleet", title: "Change web's DNS name", kind: "rename", renamed_from: "web", state: "failed", target_path: change.target_path, merged_at: 1.minute.ago, merge_sha: "d" * 40,
                                rename_facts: { "dns" => [ host, "store.example.net" ] }, files: [ { "write" => change.files.first["write"].merge("dns_name" => "store") } ], **ChangeRequest.requested_by(operator))
    renamed.save!(validate: false)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "store.example.net" => { "instance_tenant" => "fleet", "instance_name" => "web" } } } }.to_json)
    said = "Failed: Finish web's rename first (change ##{renamed.id}): until then the console can't tell that what answers as store.example.net is web"
    [ [ nil, "failed" ], [ "renamed", "applying" ], [ "rules_updated", "failed" ] ].each do |rename_step, state|
      renamed.update_columns(rename_step:, state:, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40)
      expect(install.log_lines.pluck(:text).last).to eq(said), rename_step.to_s
    end
    renamed.update_columns(merge_sha: nil, merged_at: nil, rename_step: nil, state: "waiting_for_approval") # merged on GitHub, which the console hasn't seen
    expect(install.log_lines.pluck(:text).last).to eq(said)
    # Ended here, and merged on GitHub all the same, or its name written in the file by hand.
    %w[rejected failed superseded].each do |state|
      renamed.update_columns(state:)
      expect(install.log_lines.pluck(:text).last).to(start_with("Failed: main calls web store.example.net already, but change ##{renamed.id}, which gave it that name, ended here.").and(end_with("put #{host} back in web's file on GitHub")), state)
    end
    expect(calls.map { _1["tool"] }).not_to include("ansible-playbook")
    expect(known.read).to eq("#{host} ssh-ed25519 AAAAC3Nzold\n")
  end

  it "says so when its last change deleted its file, which someone put back" do
    change.update!(merged_at: 3.hours.ago, merge_sha: "b" * 40)
    retired = ChangeRequest.create!(root: "fleet", title: "Retire web", kind: "retire", state: "rejected", files: [ { "delete" => change.target_path } ], merged_at: 1.hour.ago, merge_sha: "d" * 40, **ChangeRequest.requested_by(operator))
    expect(install.log_lines.pluck(:text).last).to eq("Failed: web's file is on main, but its last change here (##{retired.id}, Retire web) deleted it: nothing was installed. " \
                                                      "Remove the file from main, then request web again")
  end

  describe "an instance in a second zone" do
    let(:host) { "web-vm.example.org" }

    before { change.update!(files: [ { "write" => change.files.first["write"].merge("dns_zone" => "example.org") }, change.files.second ]) }

    it "is installed, and its key pinned, under its name in its own zone" do
      expect(install.state).to eq("succeeded")
      expect(connection["ansible_ssh_args"]).to include("-o HostKeyAlias=web-vm.example.org")
    end

    it "is never reached, nor its key pinned, under a name in another zone" do
      fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "web-vm.example.net" => { "instance_tenant" => "fleet", "instance_name" => "web" } } } }.to_json)
      run = install
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(run.log_lines.pluck(:text)).to include("Failed: main's file calls web web-vm.example.net, but change ##{change.id} named it web-vm.example.org: nothing was installed. Put that name back in the file on GitHub, then Retry")
      expect(calls.map { _1["tool"] }).not_to include("ansible-playbook")
    end
  end

  it "installs nothing at an address outside the tenant's network, or when it can't be read" do
    allow(guest).to receive(:ipv4).and_return("10.27.192.200")
    expect(install.log_lines.pluck(:text)).to include(a_string_including("web's guest tools report 10.27.192.200, not one in tenant fleet's 10.27.192.0/28: nothing was installed."))
    allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "no session")
    expect(install.log_lines.pluck(:text)).to include(a_string_including("the worker couldn't read web's address over the vSphere API (no session): nothing was installed."))
    expect(calls.map { _1["tool"] }).not_to include("ansible-playbook")
  end

  it "says plainly when the instance's name can't be found in DNS, and what to check" do
    recaps({ failed: 1 })
    said = "Task failed: Action failed: timed out waiting for ping module test: Failed to connect to the host via ssh: ssh: Could not resolve hostname #{host}: Name or service not known"
    fake.join("recap0").write(%(fatal: [#{host}]: FAILED! => {"changed": false, "elapsed": 900, "msg": "#{said}"}\n#{fake.join('recap0').read}))
    run = install
    expect(run).to have_attributes(state: "failed", failure_reason: "check_failed")
    expect(run.log_lines.pluck(:text)).to include(a_string_starting_with("Failed: web's name can't be found in DNS. Check that Cloudflare has its record, and that your DNS server allows private addresses in its zone, then try again."))
  end

  it "fails when the VM doesn't come up, or a service's install doesn't finish, and logs a check it couldn't start" do
    recaps({ unreachable: 1 })
    run = install
    expect(run).to have_attributes(state: "failed", failure_reason: "check_failed")
    expect(run.log_lines.pluck(:text)).to include("Failed: Can't reach web: check that it's on and that its address is right.")
    expect(calls.count { _1["tool"] == "ansible-playbook" }).to eq(1)

    fake.join("count").delete
    recaps(nil)
    expect(install.log_lines.pluck(:text)).to include("Failed: web didn't come up for Ansible: no recap in the log")

    fake.join("count").delete
    recaps({}, { failed: 1 })
    expect(install.log_lines.pluck(:text)).to include("Failed: Ansible didn't finish installing web's services: 0 unreachable, 1 failed")

    fake.join("count").delete
    recaps({}, {})
    allow(Runs).to receive(:check_services!).and_raise(ActiveRecord::ConnectionNotEstablished)
    run = install
    expect(run.state).to eq("succeeded")
    expect(run.log_lines.pluck(:text)).to include("Couldn't start the check that follows an install (ConnectionNotEstablished); Check now, on the Services tab, starts it.")
  end

  it "installs nothing when main's services file or Ansible roles aren't the ones the request approved" do
    change.update!(services_plan_hash: "f" * 64)
    run = install
    expect(run).to have_attributes(state: "failed", failure_reason: "needs_approval")
    expect(run.log_lines.pluck(:text)).to include("Failed: web's services file or Ansible roles on main aren't the ones its request approved: nothing was installed. " \
                                                  "Check and approve, on its Services tab, checks main as it is now and installs them once approved")
    expect(calls.map { _1["tool"] }).not_to include("ansible-playbook", "ansible-inventory")
  end

  it "fails when playbook.yml stops before its recap, never taking first_boot.yml's for it, or exits non-zero" do
    recaps({}, nil)
    run = install
    expect(run.state).to eq("failed")
    expect(run.log_lines.pluck(:text)).to include("Failed: Ansible didn't finish installing web's services: no recap in the log")

    fake.join("count").delete
    recaps({}, {})
    fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub(/\z/, "if [ \"$1\" = playbook.yml ]; then exit 2; fi\n"))
    expect(install.log_lines.pluck(:text)).to include("Failed: Ansible didn't finish installing web's services: 0 unreachable, 0 failed, exit status 2")
  end

  it "refuses a change that isn't a request with services, or another tenant's" do
    other = ChangeRequest.create!(root: "fleet", title: "x", kind: "request", state: "applied", **ChangeRequest.requested_by(operator), files: [ change.files.first ])
    expect { Runs.start!(job_type: "service_install", parameters: { tenant: "fleet", change_request: other.id }, actor: Audit::SYSTEM) }.to raise_error(Runs::Refused)
    new_tenant!("other", posture: "protected", vlan_id: 2702, subnet: "10.27.192.16/28", state: "ready", interface_identifier: "opt10", root_written: true)
    expect { Runs.start!(job_type: "service_install", parameters: { tenant: "other", change_request: change.id }, actor: Audit::SYSTEM) }.to raise_error(Runs::Refused)
  end

  it "takes a rebuild whose apply recorded main's services, as it took a request's (VOLUME-REBUILD)" do
    id = next_change_id
    rebuild = ChangeRequest.create!(id:, root: "fleet", title: "Rebuild web", kind: "rebuild", state: "applied", **ChangeRequest.requested_by(operator),
                                    files: [ { "write" => change.files.first["write"].merge("rebuild" => id.to_s) } ])
    expect { Runs.start!(job_type: "service_install", parameters: { tenant: "fleet", change_request: rebuild.id }, actor: Audit::SYSTEM) }.to raise_error(Runs::Refused)
    rebuild.update!(services_plan_hash: approved)
    expect(Runs.install_services!(change: rebuild, actor: Audit::SYSTEM)).to have_attributes(job_type: "service_install", parameters: { "tenant" => "fleet", "change_request" => rebuild.id })
  end

  # SSH host keys (review of #359): the volumes run is a rebuild's first contact, always; its install never touches a key.
  # It connects at the new VM's own address, which its first rebuild may have changed (owner, 2026-12-21), while its
  # DNS record may still give the old one.
  it "never forgets or replaces a pinned key, a rebuild's install included, which connects at the address the guest tools report" do
    known = workspaces.join("ssh/known_hosts")
    FileUtils.mkdir_p(known.dirname)
    known.write("#{host} ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOld\n")
    id = next_change_id
    rebuild = ChangeRequest.create!(id:, root: "fleet", title: "Rebuild web", kind: "rebuild", state: "applied", services_plan_hash: approved, host_key_retrust_at: Time.current,
                                    files: [ { "write" => change.files.first["write"].merge("rebuild" => id.to_s) } ], **ChangeRequest.requested_by(operator))
    run = Runs.install_services!(change: rebuild, actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload
    expect(run.state).to eq("succeeded")
    expect(run.log_lines.pluck(:text).grep(/Trusted|Connecting/)).to eq([ "Connecting to #{host} at 10.27.192.3, the address its guest tools report." ])
    expect(connection).to include("ansible_host" => "10.27.192.3")
    expect(connection["ansible_ssh_args"]).to include("-o UserKnownHostsFile=#{known}", "-o HostKeyAlias=#{host}")
    expect(known.read).to eq("#{host} ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOld\n")
    expect(calls.select { _1["tool"] == "ssh-keygen" }).to be_empty

    # An address outside the tenant's pool, or none to read, installs nothing.
    allow(guest).to receive(:ipv4).and_return("10.27.192.200")
    run = Runs.install_services!(change: rebuild, actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload
    expect(run).to have_attributes(state: "failed", failure_reason: "refused")
    expect(run.log_lines.pluck(:text)).to include(a_string_including("web's guest tools report 10.27.192.200, not one in tenant fleet's 10.27.192.0/28: nothing was installed."))
    allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "no session")
    run = Runs.install_services!(change: rebuild, actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload
    expect(run.log_lines.pluck(:text)).to include(a_string_including("the worker couldn't read web's address over the vSphere API (no session): nothing was installed."))
  end
end
