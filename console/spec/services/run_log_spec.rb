require "rails_helper"

# A run's log (FR-S.1): batched, capped, and kept in order even when another writer adds a line.
RSpec.describe RunLog do
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(Audit::SYSTEM)) }

  def lines = run.log_lines.pluck(:position, :stream, :text)

  it "writes a batch in one insert and one broadcast, masked, with long lines cut" do
    log = described_class.new(run, secrets: { "token" => "tok-123456" })
    expect { log.out_lines([ "a tok-123456", "b" * 5_000 ]) }
      .to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ run, :log ])).once
    expect(lines.map(&:first)).to eq([ 1, 2 ])
    expect(lines.first.last).to eq("a [token]")
    expect(lines.last.last.length).to eq(RunLog::MAX_LINE)
    log.out_lines([])
    expect(run.log_lines.count).to eq(2)
  end

  describe "a play's report" do
    def report(length, marker: "OP_WORKS_DOCKER") = %(    "msg": "#{marker} #{'x' * (length - marker.length - 14)}")

    def kept = run.log_lines.pluck(:text)

    it "is kept whole in a run that reads reports, masked all the way, and sent and shown cut" do
      log = described_class.new(run, secrets: { "token" => "tok-123456" }, reports: true)
      line = report(20_000).insert(RunLog::MAX_LINE - 5, "tok-123456").insert(15_000, "tok-123456")
      stream = Turbo::StreamsChannel.send(:stream_name_from, [ run, :log ])
      expect { log.out_lines([ line ]) }.to have_broadcasted_to(stream).with { |sent| expect(sent.length).to be < 5_000 }
      expect(kept.sole).to eq(line.gsub("tok-123456", "[token]"))
      expect(run.log_lines.sole.shown).to eq("#{kept.sole.first(RunLog::MAX_LINE)}…")
      expect(RunLog.cut?(kept.sole)).to be(false)
    end

    it "is cut like any line where the run reads none, and so is every other long line where it does" do
      described_class.new(run).out_lines([ report(20_000) ])
      log = described_class.new(run, reports: true)
      # What a program printed, as Ansible has it; a line that isn't the message alone; and the worker's own.
      log.out_lines([ %(    "stdout": "\\"msg\\": \\"OP_WORKS_DOCKER #{'x' * 9_000}"), %("msg": "OP_WORKS_DOCKER #{'x' * 9_000}"), %(    "msg": "#{'x' * 9_000}") ])
      log.console(report(9_000))
      expect(kept.map(&:length)).to eq([ RunLog::MAX_LINE ] * 5)
      expect(kept).to all(satisfy { RunLog.cut?(_1) })
    end

    it "has a limit, and so have all of a run's together" do
      stub_const("RunLog::MAX_REPORT", 10_000)
      stub_const("RunLog::MAX_REPORTS", 25_000)
      described_class.new(run, reports: true).out_lines([ report(12_000), report(10_000), report(9_000), report(5_000), report(100) ])
      expect(kept.map(&:length)).to eq([ 10_000, 10_000, RunLog::MAX_LINE, 5_000, 100 ])
      expect(kept.map { RunLog.cut?(_1) }).to eq([ true, true, true, false, false ])
    end

    it "is cut once the run is done with it" do
      log = described_class.new(run, reports: true)
      log.out_lines([ "one", report(9_000) ])
      log.cut_reports
      expect(kept).to eq([ "one", "#{report(9_000).first(RunLog::MAX_LINE)}…" ])
      expect(run.log_lines.last.shown).to eq(kept.last)
      allow(RunLogLine).to receive(:where).and_raise(ActiveRecord::StatementInvalid)
      expect { log.cut_reports }.not_to raise_error # the run succeeded all the same
    end
  end

  it "sends its lines to the run's own page and to a step's log that follows it" do
    expect { described_class.new(run).out("one") }.to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ run, :log ]))
      .with(a_string_including(%(targets="#run_#{run.id}_log, .run_#{run.id}_log")))
  end

  it "keeps no more than MAX_LINES lines, noting once where the log was cut (review R71-12)" do
    stub_const("RunLog::MAX_LINES", 3)
    log = described_class.new(run)
    log.out("one\ntwo")
    log.out_lines(%w[three four five])
    log.console("after the cut")
    expect(lines.map(&:last)).to eq([ "one", "two", "three", "The log was cut at 3 lines; later lines were not kept." ])
  end

  it "continues after a line another writer added, instead of failing on the position" do
    log = described_class.new(run)
    described_class.new(run).console("from recovery")
    log.out("from the job")
    expect(lines).to eq([ [ 1, "console", "from recovery" ], [ 2, "out", "from the job" ] ])
  end

  it "gives up after one retry rather than loop" do
    log = described_class.new(run)
    allow(RunLogLine).to receive(:insert_all!).and_raise(ActiveRecord::RecordNotUnique)
    expect { log.out("x") }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(RunLogLine).to have_received(:insert_all!).twice
  end
end
