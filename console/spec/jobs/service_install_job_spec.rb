require "rails_helper"

# A requested VM's first install of its services (SERVICES-MARKETPLACE) against stand-ins for git, ansible-inventory and
# ansible-playbook on the tool path, which record what they were given and answer as told. No VM is reached.
RSpec.describe Runs::ServiceInstallJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:host) { "web-vm.hostilecity.net" }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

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
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { host => { "instance_tenant" => "fleet", "instance_name" => "web" } } } }.to_json)
    recaps({}, { changed: 12 })
    record = %(ruby -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => <<~PLAY }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" && echo "Cloning into '$8'..." ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      n="$(cat "#{fake}/count" 2>/dev/null || echo 0)"; echo $((n + 1)) > "#{fake}/count"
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
  end

  it "fails when the VM doesn't come up, or a service's install doesn't finish, and logs a check it couldn't start" do
    recaps({ unreachable: 1 })
    run = install
    expect(run).to have_attributes(state: "failed", failure_reason: "exit_status")
    expect(run.log_lines.pluck(:text)).to include("Failed: web didn't come up for Ansible: 1 unreachable, 0 failed")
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
    id = ChangeRequest.maximum(:id).to_i + 1
    rebuild = ChangeRequest.create!(id:, root: "fleet", title: "Rebuild web", kind: "rebuild", state: "applied", **ChangeRequest.requested_by(operator),
                                    files: [ { "write" => change.files.first["write"].merge("rebuild" => id.to_s) } ])
    expect { Runs.start!(job_type: "service_install", parameters: { tenant: "fleet", change_request: rebuild.id }, actor: Audit::SYSTEM) }.to raise_error(Runs::Refused)
    rebuild.update!(services_plan_hash: approved)
    expect(Runs.install_services!(change: rebuild, actor: Audit::SYSTEM)).to have_attributes(job_type: "service_install", parameters: { "tenant" => "fleet", "change_request" => rebuild.id })
  end

  # SSH host keys (owner, 2026-12-21): a rebuild without volumes installs first, so its install is the run that trusts
  # the new VM's key; a request's install never forgets one.
  it "forgets the host's pinned key before first_boot.yml only for a rebuild its apply marked" do
    known = workspaces.join("ssh/known_hosts")
    FileUtils.mkdir_p(known.dirname)
    known.write("#{host} ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOld\n")
    expect(install.log_lines.pluck(:text).grep(/Forgot/)).to be_empty
    expect(known.read).to include(host)
    id = ChangeRequest.maximum(:id).to_i + 1
    rebuild = ChangeRequest.create!(id:, root: "fleet", title: "Rebuild web", kind: "rebuild", state: "applied", services_plan_hash: approved, host_key_retrust_at: Time.current,
                                    files: [ { "write" => change.files.first["write"].merge("rebuild" => id.to_s) } ], **ChangeRequest.requested_by(operator))
    recaps({}, { changed: 12 })
    fake.join("count").delete
    run = Runs.install_services!(change: rebuild, actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload
    expect(run.log_lines.pluck(:text)).to include("Forgot #{host}'s pinned SSH host key: the rebuild replaced its instance, so this run trusts the new key on first contact.")
    expect(known.read).not_to include(host) # the stand-in pins no new key
  end
end
