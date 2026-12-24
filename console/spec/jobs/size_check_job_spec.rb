require "rails_helper"

# The size check of one instance (P5-SIZES, FR-5.5) against stand-ins for git, ansible-inventory and ansible-playbook,
# which answer as sizes.yml's play would. No VM is reached.
RSpec.describe Runs::SizeCheckJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:report) do
    [ [ "database", "postgres", 7_500_000, nil ], [ "database", "shadetree_production", 88_400_000_000, nil ],
      [ "filesystem", "/", 6_000_000_000, 19_000_000_000 ], [ "filesystem", "/srv/my data", 94_100_000_000, 142_500_000_000 ] ]
  end

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  # What Ansible's default output prints for the play's looped debug tasks: one message per subject.
  def answer(report, recap: "ok=4 changed=0 unreachable=0 failed=0")
    messages = report.map { _1.is_a?(String) ? _1 : "OP_WORKS_SIZE #{_1.to_json}" }
    items = messages.map { "ok: [shadetree-vm.hostilecity.net] => (item=x) => {\n    \"msg\": #{_1.to_json}\n}\n" }.join
    fake.join("out").write("#{items}PLAY RECAP ****\nshadetree-vm.hostilecity.net : #{recap}\n")
  end

  before do
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "shadetree-vm.hostilecity.net" => { "instance_tenant" => "legacy/shadetree", "instance_name" => "shadetree" } } } }.to_json)
    answer(report)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], ssh: ENV["ANSIBLE_SSH_ARGS"], callback: ENV.values_at("ANSIBLE_STDOUT_CALLBACK", "ANSIBLE_CALLBACK_RESULT_FORMAT", "ANSIBLE_DISPLAY_OK_HOSTS") }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(if [ "$ANSIBLE_DISPLAY_OK_HOSTS" = True ]; then cat "#{fake}/out"; else grep -v '"msg":' "#{fake}/out"; fi) }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("Runs::SizeCheckJob::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("Runs::SizeCheckJob::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  def check
    run = Runs.check_sizes!(tenant: "legacy/shadetree", name: "shadetree", actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  it "runs sizes.yml against the host, not in check mode, and keeps each database's and filesystem's size" do
    run = check
    expect(run).to have_attributes(state: "succeeded", summary: "2 databases, 2 filesystems measured.")
    expect(calls.last["args"]).to include("sizes.yml", "--limit", "shadetree-vm.hostilecity.net")
    expect(calls.last["args"]).not_to include("--check")
    expect(SizeSample.order(:kind, :subject).pluck(:kind, :subject, :bytes, :capacity)).to eq([
      [ "database", "postgres", 7_500_000, nil ], [ "database", "shadetree_production", 88_400_000_000, nil ],
      [ "filesystem", "/", 6_000_000_000, 19_000_000_000 ], [ "filesystem", "/srv/my data", 94_100_000_000, 142_500_000_000 ]
    ])
    expect(SizeSample.pluck(:run_id).uniq).to eq([ run.id ])
  end

  it "notes that the instance has the saved key once it let the console in" do
    vm_access!
    box = Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true, console_key: console_key(:second))
    answer(report, recap: "ok=0 changed=0 unreachable=1 failed=0")
    check
    expect(box.reload.console_key).to eq(console_key(:second))
    answer(report)
    check
    expect(box.reload.console_key).to eq(console_key)
  end

  # SYSTEM-DISK-GROW: what is behind the root filesystem, best effort.
  it "keeps what the play says of the system disk, and what it had when that isn't a reading" do
    box = Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true)
    disk = ->(text) { answer([ *report, "OP_WORKS_DISK #{text}" ]) && check && box.reload.system_disk }
    expect(disk.({ layout: "swap", disk: "sda", unused: 21_474_836_480, why: nil }.to_json)).to include("layout" => "swap", "unused" => 21_474_836_480, "why" => nil)
    [ "not json", "[]", '{"unused":-1}', '{"unused":"1"}', '{"unused":1,"why":2}' ].each { |bad| expect(disk.(bad)).to include("unused" => 21_474_836_480) }
    expect(Run.last.state).to eq("succeeded")
    expect(disk.({ layout: nil, disk: nil, unused: 0, why: "partition sda2 is in the way" }.to_json)).to include("layout" => nil, "unused" => 0, "why" => "partition sda2 is in the way")
  end

  it "fails on an unfinished play, no report, or a report of the wrong shape, keeping nothing" do
    answer(report, recap: "ok=1 changed=0 unreachable=1 failed=0")
    expect(lines(check).last).to eq("Failed: The size check didn't finish: 1 unreachable, 0 failed.")
    [ [ "database", "x", -1, nil ], [ "database", "x", 2**63, nil ], [ "disk", "x", 1, nil ], [ "filesystem", "/", 1, nil ], [ "database", "", 1, nil ],
      [ "database", "x", "12", nil ], "OP_WORKS_SIZE not json" ].each do |bad|
      answer([ bad ])
      expect(lines(check).last).to eq("Failed: The play's report isn't the shape sizes.yml prints.")
    end
    fake.join("out").write("PLAY RECAP ****\n")
    expect(lines(check).last).to eq("Failed: The size check didn't finish.")
    expect(SizeSample.count).to eq(0)
  end

  it "keeps nothing for a host with nothing reported, and keeps the filesystems when the databases can't be read (R157-2)" do
    answer([])
    expect(check.summary).to eq("0 databases, 0 filesystems measured.")
    expect(SizeSample.count).to eq(0)
    answer([ "OP_WORKS_SIZES_ERROR #{%(psql: role "postgres" does not exist).to_json}", report.last ])
    expect(check.summary).to eq("0 databases, 1 filesystems measured. The databases couldn't be read: psql: role \"postgres\" does not exist")
    answer([ "OP_WORKS_SIZES_ERROR \"\"" ])
    expect(check.summary).to end_with("The databases couldn't be read: no message")
  end

  it "sets Ansible's default output with JSON results, whatever ansible.cfg says (R157-6)" do
    check
    expect(calls.last["callback"]).to eq([ "ansible.builtin.default", "json", "True" ])
  end

  # Started once its request is applied (Runs::ApplyJob): with no volumes and no services, the first to log in to it.
  describe "a new instance" do
    let(:host) { "web-1-vm.example.net" }
    let(:guest) { instance_double(VsphereGuestinfo, ipv4: "10.27.192.3") }
    let(:write) do
      { "name" => "web-1", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
        "image_ovf" => "/rails/storage/images/d.ova", "disk_label" => "disk0" }
    end
    let!(:created) do
      new_tenant!("shop", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
      ChangeRequest.create!(root: "shop", title: "Request web-1", kind: "request", state: "applied", merged_at: 5.minutes.ago, files: [ { "write" => write } ], **ChangeRequest.requested_by(operator))
    end

    before do
      save("vsphere", { server: "esxi.lan", user: "svc-console" }, "vsphere-#{'p' * 20}")
      allow(VsphereGuestinfo).to receive(:new).and_return(guest)
      fake.join("inventory.json").write({ "_meta" => { "hostvars" => { host => { "instance_tenant" => "shop", "instance_name" => "web-1" } } } }.to_json)
      fake.join("out").write("ok: [#{host}] => (item=x) => {\n    \"msg\": \"OP_WORKS_SIZE [\\\"filesystem\\\", \\\"/\\\", 6000, 19000]\"\n}\nPLAY RECAP ****\n#{host} : ok=4 changed=0 unreachable=0 failed=0\n")
    end

    def measure
      run = Runs.check_sizes!(tenant: "shop", name: "web-1", actor: Audit::SYSTEM)
      described_class.perform_now(run.id)
      run.reload
    end

    def played = calls.select { _1["tool"] == "ansible-playbook" }.map { _1["args"].first }

    it "is reached at its own address once it has one and its first boot is done, then measured" do
      allow_any_instance_of(described_class).to receive(:sleep) # rubocop:disable RSpec/AnyInstance
      allow(guest).to receive(:ipv4).and_return(nil, "10.27.192.3") # it has none at first
      run = measure
      expect(run.state).to eq("succeeded"), lines(run).last
      expect(played).to eq(%w[first_boot.yml sizes.yml])
      expect(lines(run)).to include("Connecting to #{host} at 10.27.192.3, the address its guest tools report.")
      expect(SizeSample.distinct.pluck(:tenant, :name, :subject, :bytes)).to eq([ [ "shop", "web-1", "/", 6000 ] ]) # the stand-in prints it for both playbooks
    end

    it "measures nothing, saying why, when it can't be reached there" do
      allow(guest).to receive(:ipv4).and_return("10.27.192.200")
      expect(lines(measure)).to include(a_string_including("not one in tenant shop's 10.27.192.0/28: nothing was measured"))
      allow(guest).to receive(:ipv4).and_return("10.27.192.3")
      fake.join("out").write("PLAY RECAP ****\n#{host} : ok=1 changed=0 unreachable=0 failed=1\n")
      expect(lines(measure)).to include("Failed: web-1's first boot didn't finish: nothing was measured.")
      fake.join("out").write("PLAY RECAP ****\n#{host} : ok=0 changed=0 unreachable=1 failed=0\n")
      expect(lines(measure)).to include(a_string_starting_with("Failed: Can't reach web-1"))
      allow_any_instance_of(Integration).to receive(:credential).and_wrap_original { |credential| credential.receiver.provider == "vsphere" ? raise(CredentialBox::Unreadable) : credential.call } # rubocop:disable RSpec/AnyInstance
      expect(lines(measure)).to include("Failed: the ESXi host's credential can't be opened by this worker: test it in Settings. Nothing was measured")
      Integration.where(provider: "vsphere").delete_all
      expect(lines(measure)).to include("Failed: The ESXi host isn't set up in Settings, Integrations: nothing was measured")
      expect(SizeSample.count).to eq(0)
    end

    it "is reached by name, needing no vSphere, once it isn't new, or when the inventory has another name for it" do
      created.update!(files: [ { "write" => write.merge("dns_name" => "store") } ])
      expect(measure.state).to eq("succeeded")
      created.update!(files: [ { "write" => write } ], merged_at: 3.hours.ago)
      Integration.where(provider: "vsphere").delete_all
      expect(measure.state).to eq("succeeded")
      expect(played).to eq(%w[sizes.yml sizes.yml])
      expect(guest).not_to have_received(:ipv4)
    end

    # Every run but a rename's own goes by the same rule (AnsibleWork#pin_renamed!), the daily checks too.
    it "isn't reached while a change of its DNS name is unfinished, and only by its pinned key after one, until it is rebuilt" do
      renamed = ChangeRequest.new(root: "shop", title: "Change web-1's DNS name", kind: "rename", renamed_from: "web-1", state: "failed", rename_step: "renamed", target_path: created.target_path, merged_at: 1.minute.ago,
                                  merge_sha: "d" * 40, rename_facts: { "dns" => [ "old.example.net", host ] }, files: [ { "write" => write } ], **ChangeRequest.requested_by(operator))
      renamed.save!(validate: false)
      expect(lines(measure).last).to include("Finish web-1's rename first (change ##{renamed.id})")
      expect(played).to be_empty
      strict = -> { calls.select { _1["tool"] == "ansible-playbook" }.last["ssh"][/StrictHostKeyChecking=\S+/] }
      [ { rename_step: "hostnames_moved" }, { rename_step: "done", state: "applied" } ].each do |now|
        renamed.update_columns(now)
        expect(measure.state).to eq("succeeded")
        expect(strict.()).to eq("StrictHostKeyChecking=yes")
      end
      id = next_change_id
      ChangeRequest.create!(id:, root: "shop", title: "Rebuild web-1", kind: "rebuild", state: "applied", merged_at: 1.second.ago, merge_sha: "e" * 40, files: [ { "write" => write.merge("rebuild" => id.to_s) } ], **ChangeRequest.requested_by(operator))
      expect(measure.state).to eq("succeeded")
      expect(strict.()).to eq("StrictHostKeyChecking=accept-new")
    end
  end
end
