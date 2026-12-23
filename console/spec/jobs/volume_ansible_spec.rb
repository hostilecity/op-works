require "rails_helper"

# A Delete's unmount from inside the apply run (VOLUME-DISKS part 3): ansible/volumes.yml with volumes_unmount, limited
# to the instance, against stand-ins for ansible-inventory and ansible-playbook. No VM is reached.
RSpec.describe Runs::VolumeAnsible do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspace) { Pathname(Dir.mktmpdir) }
  let(:run) { Runs.start!(job_type: "plan", parameters: { root: "legacy/fleet" }, actor: operator) }
  let(:host) { "db-1.example.net" }

  before do
    workspace.join("repo/ansible").mkpath
    hostvars = { host => { "instance_tenant" => "legacy/fleet", "instance_name" => "db-1" } }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    fake.join("out").write("PLAY RECAP ****\n#{host} : ok=3 changed=2 unreachable=0 failed=0\n")
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(cat "#{fake}/out") }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("Runs::AnsibleWork::KNOWN_HOSTS", -> { workspace.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspace ]) }

  it "plays volumes.yml on the instance alone with the volume to unmount, as the VM access user" do
    ansible = described_class.new(run:, credentials: { "vm_access" => "key" }, ssh_user: "opsuser")
    recap = ansible.unmount(RunLog.new(run), workspace, "legacy/fleet", "db-1", "data")
    expect(recap).to have_attributes(finished?: true, changed: 2)
    args = fake.join("calls").read.lines.map { JSON.parse(_1) }.last["args"]
    expect(args.first(3)).to eq([ "volumes.yml", "--limit", host ])
    expect(args).to include({ "volumes_unmount" => "data" }.to_json)
    expect(args).not_to include("--check")
    expect(JSON.parse(workspace.join("ssh/connection.json").read)).to include("ansible_user" => "opsuser")
  end
end
