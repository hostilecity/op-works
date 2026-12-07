require "rails_helper"

# The size check of one instance (P5-SIZES, FR-5.5) against stand-ins for git, ansible-inventory and ansible-playbook,
# which answer as sizes.yml's play would. No VM is reached.
RSpec.describe Runs::SizeCheckJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:report) { { "databases" => [ %w[postgres 7500000], %w[shadetree_production 88400000000] ], "filesystems" => [ %w[/ 20000000000 6000000000], %w[/srv/pgdata 150000000000 94100000000] ] } }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  # What Ansible's default output prints for the play's debug task.
  def answer(report, recap: "ok=4 changed=0 unreachable=0 failed=0")
    msg = report.is_a?(String) ? report : "OP_WORKS_SIZES #{report.to_json}"
    fake.join("out").write("ok: [shadetree-vm.hostilecity.net] => {\n    \"msg\": #{msg.to_json}\n}\nPLAY RECAP ****\nshadetree-vm.hostilecity.net : #{recap}\n")
  end

  before do
    save("github", { repository: "hostilecity/op-works" }, "github_pat_#{'g' * 40}")
    save("vm_access", { user: "engineer" }, ssh_key)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "shadetree-vm.hostilecity.net" => { "instance_project" => "shadetree", "instance_name" => "shadetree" } } } }.to_json)
    answer(report)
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
    stub_const("Runs::SizeCheckJob::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("Runs::SizeCheckJob::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  def check
    run = Runs.check_sizes!(project: "shadetree", name: "shadetree", actor: operator)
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
      [ "filesystem", "/", 6_000_000_000, 20_000_000_000 ], [ "filesystem", "/srv/pgdata", 94_100_000_000, 150_000_000_000 ]
    ])
    expect(SizeSample.pluck(:run_id).uniq).to eq([ run.id ])
  end

  it "fails on an unfinished play, no report, or a report of the wrong shape, keeping nothing" do
    answer(report, recap: "ok=1 changed=0 unreachable=1 failed=0")
    expect(lines(check).last).to eq("Failed: The size check didn't finish: 1 unreachable, 0 failed.")
    answer("nothing to see")
    expect(lines(check).last).to eq("Failed: The play reported no sizes.")
    answer("OP_WORKS_SIZES {\"databases\": [[\"x\", \"-1\"]], \"filesystems\": []}")
    expect(lines(check).last).to eq("Failed: The play's report isn't the shape sizes.yml prints.")
    answer("OP_WORKS_SIZES not json")
    expect(lines(check).last).to eq("Failed: The play's report isn't the shape sizes.yml prints.")
    fake.join("out").write("PLAY RECAP ****\n")
    expect(lines(check).last).to eq("Failed: The size check didn't finish.")
    expect(SizeSample.count).to eq(0)
  end

  it "keeps nothing for a host with no databases or filesystems reported" do
    answer({ "databases" => [], "filesystems" => [] })
    expect(check.summary).to eq("0 databases, 0 filesystems measured.")
    expect(SizeSample.count).to eq(0)
  end
end
