require "rails_helper"

# Runs::Command's own edges (P1-IMPORT; reviews R76-9, R76-12): output kept out of the log, and a tool that can't start.
RSpec.describe Runs::Command do
  let(:operator) { create(:operator) }
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "running", **Run.starter_columns(operator)) }
  let(:log) { RunLog.new(run) }
  let(:dir) { Pathname(Dir.mktmpdir) }

  after { FileUtils.rm_rf(dir) }

  before { stub_const("Runs::Command::TOOLS", described_class::TOOLS + %w[sh]) }

  it "sends standard output to a 0600 file, not the log, while errors and the command still reach the log" do
    out = dir.join("out.json")
    described_class.new(log).run([ "sh", "-c", "echo '{\"secret\":1}'; echo warning >&2; cat" ], chdir: dir.to_s, stdout_to: out.to_s)
    expect(out.read).to eq(%({"secret":1}\n)) # stdin is empty: cat ends at once
    expect(format("%o", out.stat.mode & 0o777)).to eq("600")
    expect(run.log_lines.pluck(:text)).to eq([ "$ sh -c echo '{\"secret\":1}'; echo warning >&2; cat (output kept for the run, not shown)", "warning", "Finished." ])
  end

  it "closes both ends of its pipe when the tool can't start" do
    before_count = Dir.children("/proc/self/fd").size
    3.times { expect { described_class.new(log).run(%w[sh -c true], chdir: dir.join("missing").to_s) }.to raise_error(Errno::ENOENT) }
    expect(Dir.children("/proc/self/fd").size).to be <= before_count
  end

  # A tool whose output all goes to a file, or nowhere, ends its output at once: a reboot's look (Runs::RebootJob) waited for ssh
  # however long it took.
  it "stops a tool at its time, and watches the run, though its output ended at once" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    quiet = { chdir: dir.to_s, stdout_to: dir.join("out").to_s, quiet: true }
    expect { described_class.new(log, timeout: 1).run([ "sh", "-c", "sleep 30" ], **quiet) }.to raise_error(Runs::Failure, /ran longer than 1/)
    expect { described_class.new(log, on_tick: -> { false }, tick_every: 0.3).run([ "sh", "-c", "sleep 30" ], **quiet) }.to raise_error(Runs::Ended)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 15
    expect(described_class.new(log, timeout: 10).run([ "sh", "-c", "sleep 0.5; echo done; exit 3" ], allow_failure: true, **quiet)).to eq(3)
    expect(dir.join("out").read).to eq("done\n")
  end
end
