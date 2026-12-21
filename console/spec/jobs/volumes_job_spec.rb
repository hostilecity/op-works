require "rails_helper"

# The volumes step (VOLUME-DISKS part 2, ADR 0017) against stand-ins for git, ansible-inventory and ansible-playbook. No
# VM is reached. A tenant of the spec's own.
RSpec.describe Runs::VolumesJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:vsphere_password) { "vsphere-#{'p' * 20}" }
  let(:guest) { instance_double(VsphereGuestinfo, ipv4: "10.27.192.3") }
  let(:host) { "web-vm.example.net" }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  def answer(recap) = fake.join("out").write("PLAY RECAP ****\n#{host} : #{recap}\n")

  def mount
    run = Runs.mount_volumes!(tenant: "web", name: "web", actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    Tenant.new_tenant(name: "web", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", root_written: true).save!
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    save("vsphere", { server: "esxi.lan", user: "svc-console" }, vsphere_password)
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    hostvars = { host => { "instance_tenant" => "web", "instance_name" => "web", "instance_volumes" => [ { "name" => "data", "unit" => 1 } ] } }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    record = %(ruby -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(cat "#{fake}/out") }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("#{described_class}::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("#{described_class}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  it "plays volumes.yml on the instance alone, from main, and says what it did" do
    answer("ok=3 changed=1 unreachable=0 failed=0")
    run = mount
    expect(run).to have_attributes(state: "succeeded", commit_sha: "a" * 40, summary: "web's volumes are mounted, from aaaaaaa: 1 tasks changed.")
    expect(calls.last["args"]).to include("volumes.yml", "--limit", host)
    expect(calls.last["args"]).not_to include("--check")
  end

  # A Grow that left its instance off marked its filesystem as not grown (owner, 2026-12-21): this step grows it. Only a
  # volume this run mounted, by its path (review of #358).
  it "clears the mark of each Grow of a volume attached to the instance now, once it succeeds, and no other" do
    ungrown = lambda do |instance, path, attached_to: instance, root: "web"|
      Volume.create!(tenant: "web", address: "vsphere_virtual_disk.#{File.basename(path, '.vmdk')}", path:, name: File.basename(path, ".vmdk"), instance_name: attached_to, observed_at: Time.current) unless attached_to == :gone
      change = ChangeRequest.new(root:, title: "Grow a volume", kind: "volume_grow", state: "applied", volume_path: path, target_path: "tf-config/tenants/web/instance_#{instance}.tf",
                                 filesystem_ungrown_at: Time.current, files: [], **ChangeRequest.requested_by(operator))
      change.save!(validate: false)
      change
    end
    own = ungrown.("web", "volumes/web/data.vmdk")
    moved = ungrown.("old", "volumes/old/logs.vmdk", attached_to: "web") # attached to web since
    renamed = ungrown.("web", "volumes/web/cache.vmdk", root: "legacy/web") # its tenant moved or renamed since its Grow
    elsewhere = ungrown.("web", "volumes/web/media.vmdk", attached_to: "api") # attached elsewhere since
    retired = ungrown.("web", "volumes/web/old.vmdk", attached_to: nil) # kept by a retire of web
    deleted = ungrown.("web", "volumes/web/tmp.vmdk", attached_to: :gone)
    answer("ok=1 changed=0 unreachable=0 failed=1")
    mount
    expect(own.reload.filesystem_ungrown_at).to be_present # a failure leaves Disks' Grow filesystem
    answer("ok=3 changed=1 unreachable=0 failed=0")
    run = mount
    expect([ own, moved, renamed ].map { _1.reload.filesystem_ungrown_at }).to eq([ nil, nil, nil ])
    expect([ elsewhere, retired, deleted ].map { _1.reload.filesystem_ungrown_at }).to all(be_present)
    expect(lines(run)).to include("Filesystem grown on volumes/web/data.vmdk, volumes/old/logs.vmdk, and volumes/web/cache.vmdk, as a Grow that found its instance off left it: " \
                                  "Disks no longer says it isn't.")
    expect(lines(mount).grep(/Filesystem grown/)).to be_empty
  end

  it "fails, saying so, when the play doesn't finish" do
    answer("ok=1 changed=0 unreachable=0 failed=1")
    run = mount
    expect(run).to have_attributes(state: "failed", failure_reason: "exit_status", summary: "web's volumes aren't all mounted: 0 unreachable, 1 failed. Read the log, then Retry.")
    fake.join("out").write("")
    expect(mount.summary).to eq("web's volumes aren't all mounted. Read the log, then Retry.")
  end

  describe "after a rebuild (VOLUME-REBUILD)" do
    let(:values) do
      { "name" => "web", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
        "image_ovf" => "/rails/storage/images/debian13.ova", "disk_uuid" => true }
    end

    def rebuild!(services_plan_hash: "f" * 64)
      id = ChangeRequest.maximum(:id).to_i + 1
      ChangeRequest.create!(id:, root: "web", title: "Rebuild web", kind: "rebuild", state: "applied", files: [ { "write" => values.merge("rebuild" => id.to_s) } ],
                            services_plan_hash:, **ChangeRequest.requested_by(operator))
    end

    def mount_after(change)
      run = Runs.mount_volumes!(tenant: "web", name: "web", actor: operator, change:)
      described_class.perform_now(run.id)
      run.reload
    end

    it "installs the instance's services again only once its volumes are mounted" do
      change = rebuild!
      answer("ok=1 changed=0 unreachable=0 failed=1")
      expect(mount_after(change).state).to eq("failed")
      expect(Run.where(job_type: "service_install")).to be_empty
      answer("ok=3 changed=0 unreachable=0 failed=0")
      run = mount_after(change)
      expect(run.parameters).to eq("tenant" => "web", "instance" => "web", "change_request" => change.id)
      expect(Run.find_by!(job_type: "service_install").parameters).to eq("tenant" => "web", "change_request" => change.id)
      expect(lines(run)).to include("Installing web's services again with Ansible, in a run of its own.")
    end

    it "installs nothing for a rebuild without services, and logs an install it couldn't start" do
      answer("ok=3 changed=0 unreachable=0 failed=0")
      expect(mount_after(rebuild!(services_plan_hash: nil)).state).to eq("succeeded")
      expect(Run.where(job_type: "service_install")).to be_empty
      allow(Runs).to receive(:install_services!).and_raise(ActiveRecord::ConnectionTimeoutError)
      run = mount_after(rebuild!)
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("Couldn't start the install of web's services (ConnectionTimeoutError); Retry on its Services tab starts it.")
    end

    it "takes only an applied rebuild of the same instance" do
      change = rebuild!
      other = ChangeRequest.create!(root: "web", title: "Resize web", kind: "resize", state: "applied", files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
      [ [ other, "isn't a rebuild of this instance" ] ].each do |wrong, message|
        expect { Runs.start!(job_type: "volumes", parameters: { tenant: "web", instance: "web", change_request: wrong.id }, actor: operator) }
          .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => message) }
      end
      expect { Runs.start!(job_type: "volumes", parameters: { tenant: "web", instance: "other", change_request: change.id }, actor: operator) }.to raise_error(Runs::Refused)
    end
  end
end
