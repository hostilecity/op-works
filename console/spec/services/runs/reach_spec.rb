require "rails_helper"

# What a playbook's log says of getting into the instance (Runs::Reach): Ansible's own lines about its one host only.
RSpec.describe Runs::Reach do
  let(:run) { Run.create!(job_type: "service_check", state: "running", parameters: {}, root: "fleet", **Run.starter_columns(create(:operator))) }

  def recap(unreachable: 0, failed: 0, host: "web.example.net") = "#{host}   : ok=3    changed=0    unreachable=#{unreachable}    failed=#{failed}    skipped=1"

  # playbooks: each one's lines.
  def problem(*playbooks)
    run.log_lines.delete_all
    lines = playbooks.flat_map { |out| [ [ "console", "$ ansible-playbook playbook.yml --limit web.example.net --check" ], *out.map { [ "out", _1 ] }, [ "console", "Finished." ] ] }
    lines.each.with_index(1) { |(stream, text), position| run.log_lines.create!(stream:, text:, position:) }
    described_class.problem(run)
  end

  def fatal(kind, message, host: "web.example.net") = "fatal: [#{host}]: #{kind} => {\"changed\": false, \"msg\": \"#{message}\"}"

  it "names the problem from the host's last fatal line, on one line or several" do
    { "Permission denied (publickey)." => :sign_in, "Host key verification failed." => :host_key, "Connection refused" => :reach, "No space left on device" => :disk,
      "mkdir: cannot create directory: Permission denied" => :reach }.each do |said, found|
      expect(problem([ fatal("UNREACHABLE!", "Task failed: #{said}"), recap(unreachable: 1) ])).to eq(found), said
    end
    expect(problem([ "fatal: [web.example.net]: UNREACHABLE! => {", %(    "msg": "Permission denied (publickey)."), "}", recap(unreachable: 1) ])).to eq(:sign_in)
    expect(problem([ fatal("FAILED!", "Task failed: Missing sudo password"), recap(failed: 1) ])).to eq(:sudo)
    expect(problem([ fatal("UNREACHABLE!", "x") ])).to eq(:reach) # stopped before its recap
    expect(problem([ recap(unreachable: 1) ])).to eq(:reach)
    expect(problem([ recap ], [ recap(unreachable: 1) ])).to eq(:reach) # any of a run's playbooks
  end

  it "takes nothing from what a task printed, another host's lines, or a playbook that finished" do
    printed = %q(fatal: [web.example.net]: FAILED! => {"changed": true, "msg": "non-zero return code", "stdout": "web.example.net : ok=1 changed=0 unreachable=2 failed=0 \"msg\": \"Missing sudo password\""})
    expect(problem([ printed, recap(failed: 1) ])).to be_nil
    expect(problem([ "unreachable=2", "a line with unreachable=2 in it", recap(failed: 1) ])).to be_nil
    expect(problem([ recap(unreachable: 2, host: "db.example.net"), fatal("UNREACHABLE!", "x", host: "db.example.net"), recap(failed: 1) ])).to be_nil
    expect(problem([ fatal("FAILED!", "Missing sudo password"), "...ignoring", recap ])).to be_nil
    expect(problem([])).to be_nil
    run.log_lines.delete_all
    run.log_lines.create!(stream: "out", text: recap(unreachable: 1), position: 1) # no playbook was run
    expect(described_class.problem(run)).to be_nil
  end

  it "links the runbook only for what it is about" do
    guided = described_class::WORDS.keys.select { described_class.guide(described_class.words(_1, "web")) }
    expect(guided).to eq(%i[sign_in host_key sudo])
    expect(described_class.said("Ansible didn't finish on web")).to be_nil
  end
end
