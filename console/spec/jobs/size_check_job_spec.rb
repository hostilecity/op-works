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
    save("github", { repository: "hostilecity/op-works" }, "github_pat_#{'g' * 40}")
    save("vm_access", { user: "engineer" }, ssh_key)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "shadetree-vm.hostilecity.net" => { "instance_tenant" => "legacy/shadetree", "instance_name" => "shadetree" } } } }.to_json)
    answer(report)
    record = %(ruby -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], callback: ENV.values_at("ANSIBLE_STDOUT_CALLBACK", "ANSIBLE_CALLBACK_RESULT_FORMAT", "ANSIBLE_DISPLAY_OK_HOSTS") }.to_json) }' -- "$(basename "$0")" "$@")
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
end
