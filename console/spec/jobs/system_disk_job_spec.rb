require "rails_helper"

# The system disk's step (SYSTEM-DISK-GROW, FR-2.3) against stand-ins for git, ansible-inventory and ansible-playbook. No VM
# is reached. What the guest's script does is ansible/tests/real_system_disk.py's.
RSpec.describe Runs::SystemDiskJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:host) { "web-vm.example.net" }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  # What Ansible's default output prints for the role's debug tasks, and the recap.
  def answer(recap, *messages)
    said = messages.map { "ok: [#{host}] => {\n    \"msg\": #{_1.to_json}\n}\n" }.join
    fake.join("out").write("#{said}PLAY RECAP ****\n#{host} : #{recap}\n")
  end

  def found(**over) = "OP_WORKS_DISK #{{ layout: 'swap', disk: 'sda', unused: 0, why: nil, **over }.to_json}"

  def grow
    run = Runs.grow_system_disk!(tenant: "web", name: "web", actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    Tenant.new_tenant(name: "web", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", root_written: true).save!
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    hostvars = { host => { "instance_tenant" => "web", "instance_name" => "web" } }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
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

  let!(:web) { Instance.create!(tenant: "web", name: "web", address: "module.web", in_git: true, in_state: true) }

  it "plays system_disk.yml on the instance alone, keeps what it left, and has the disk measured again" do
    answer("ok=6 changed=1 unreachable=0 failed=0", found)
    run = grow
    expect(run).to have_attributes(state: "succeeded", commit_sha: "a" * 40, summary: "web's filesystem uses the whole disk now.")
    expect(calls.last["args"]).to include("system_disk.yml", "--limit", host)
    expect(calls.last["args"].join).not_to include("system_disk_read")
    expect(web.reload.system_disk).to include("layout" => "swap", "unused" => 0, "why" => nil)
    expect(Run.find_by!(job_type: "size_check").parameters).to eq("tenant" => "web", "instance" => "web")
  end

  it "leaves swap where it is when nobody was told that it moves, and says how to start it" do
    answer("ok=5 changed=0 unreachable=0 failed=1", found(unused: 21_474_836_480), 'OP_WORKS_DISK_FAILED "swap is in the way, and nobody was told that it moves: start it again with Grow filesystem on its Disks tab"')
    run = Runs.grow_system_disk!(tenant: "web", name: "web", actor: Audit::SYSTEM, keep_swap: true)
    described_class.perform_now(run.id)
    expect(calls.last["args"]).to include({ system_disk_keep_swap: true }.to_json)
    expect(lines(run).last).to eq("Failed: web's filesystem wasn't grown: swap is in the way, and nobody was told that it moves: start it again with Grow filesystem on its Disks tab.")
    expect(SystemDisk.new(web.reload)).to have_attributes(state: :failed, moves_swap?: true)
    grow
    expect(calls.last["args"].join).not_to include("keep_swap")
  end

  it "says so when there was nothing to do, and keeps that when the measuring can't start" do
    answer("ok=6 changed=0 unreachable=0 failed=0", found)
    allow(Runs).to receive(:check_sizes!).and_raise(ActiveRecord::ConnectionTimeoutError)
    run = grow
    expect(run).to have_attributes(state: "succeeded", summary: "web's filesystem already used the whole disk.")
    expect(lines(run)).to include("Couldn't start the measuring of web's disks (ConnectionTimeoutError): the daily check does it.")
  end

  it "fails with the script's own reason, keeping what it read" do
    answer("ok=5 changed=0 unreachable=0 failed=1", found(unused: 21_474_836_480), 'OP_WORKS_DISK_FAILED "900 MB is swapped out, which doesn\'t fit in memory now"')
    run = grow
    expect(run.state).to eq("failed")
    expect(lines(run).last).to eq("Failed: web's filesystem wasn't grown: 900 MB is swapped out, which doesn't fit in memory now.")
    expect(web.reload.system_disk).to include("unused" => 21_474_836_480)
    expect(Run.where(job_type: "size_check")).to be_empty
  end

  it "fails without a reason when there is none to give, or nothing was read" do
    answer("ok=1 changed=0 unreachable=0 failed=1")
    expect(lines(grow).last).to eq("Failed: web's filesystem wasn't grown.")
    answer("ok=6 changed=1 unreachable=0 failed=0", "OP_WORKS_DISK nonsense")
    expect(lines(grow).last).to eq("Failed: web's filesystem wasn't grown.")
    expect(web.reload.system_disk).to be_nil
  end

  describe "the look before a Grow is merged (Runs::SystemDiskAnsible)" do
    it "plays the same playbook only to read" do
      stub_const("Runs::SystemDiskAnsible::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
      answer("ok=3 changed=0 unreachable=0 failed=0", found(why: "partition sda2 is in the way"))
      run = Run.create!(job_type: "apply", root: "web", state: "running", **Run.starter_columns(operator))
      FileUtils.mkdir_p(workspaces.join("w/repo/ansible"))
      reader = Runs::SystemDiskAnsible.new(run:, credentials: { "vm_access" => ssh_key }, ssh_user: "engineer")
      read = -> { reader.read(RunLog.new(run), workspaces.join("w"), "web", "web") }
      expect(read.()).to eq("layout" => "swap", "unused" => 0, "why" => "partition sda2 is in the way")
      expect(calls.last["args"]).to include("system_disk.yml", host)
      expect(calls.last["args"].join(" ")).to include("system_disk_read")
      run.log_lines.delete_all
      answer("ok=0 changed=0 unreachable=1 failed=0")
      expect(read.()).to be_nil
    end
  end
end
