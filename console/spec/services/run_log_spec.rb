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
