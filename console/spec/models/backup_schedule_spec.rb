require "rails_helper"

# When a backup policy runs (LOCAL-TIME, FR-5.1; owner, 2026-12-26), as its timers do (ansible/tests/real_backup_timers.py).
RSpec.describe BackupSchedule do
  def runs(count, now, **inputs)
    schedule = described_class.new({ "method" => "pg_dump", "interval" => "daily", "at" => "02:00" }.merge(inputs.transform_keys(&:to_s)))
    count.times.map { now = schedule.next_at(now:) }.map(&:utc)
  end

  it "finds the next run of each kind, in UTC without a zone" do
    now = Time.utc(2026, 12, 16, 14, 2) # a Wednesday
    expect(runs(1, now, method: "pgbackrest")).to eq([ Time.utc(2026, 12, 17, 2) ])
    expect(runs(1, now, at: "15:00")).to eq([ Time.utc(2026, 12, 16, 15) ])
    expect(runs(1, now, interval: "weekly")).to eq([ Time.utc(2026, 12, 20, 2) ])
    expect(runs(1, now, interval: "monthly")).to eq([ Time.utc(2027, 1, 1, 2) ])
    pgbackrest = described_class.new("method" => "pgbackrest", "at" => "21:00", "zone" => "America/New_York")
    expect([ Time.utc(2026, 12, 21, 2), Time.utc(2026, 12, 20, 2) ].map { pgbackrest.kind_at(_1) }).to eq(%w[Full Differential]) # Sunday evening there, then Saturday
  end

  it "keeps its local time all year, and runs an hour later, once, on the night the clocks skip it" do
    expect(runs(3, Time.utc(2027, 3, 13), zone: "America/New_York")).to eq([ Time.utc(2027, 3, 13, 7), Time.utc(2027, 3, 14, 7), Time.utc(2027, 3, 15, 6) ])
    expect(runs(2, Time.utc(2027, 3, 8), zone: "America/New_York", interval: "weekly", at: "02:30")).to eq([ Time.utc(2027, 3, 14, 7, 30), Time.utc(2027, 3, 21, 6, 30) ])
    expect(runs(3, Time.utc(2027, 11, 6), zone: "America/New_York", at: "01:30")).to eq([ Time.utc(2027, 11, 6, 5, 30), Time.utc(2027, 11, 7, 5, 30), Time.utc(2027, 11, 8, 6, 30) ])
  end

  it "finds the last run due by a time, or none without a time of its own" do
    daily = described_class.new("method" => "pg_dump", "interval" => "daily", "at" => "02:00", "zone" => "America/New_York")
    expect([ Time.utc(2026, 12, 22, 7), Time.utc(2026, 12, 22, 6, 59), Time.utc(2027, 3, 14, 7) ].map { daily.last_due(_1) }).to eq([ Time.utc(2026, 12, 22, 7), Time.utc(2026, 12, 21, 7), Time.utc(2027, 3, 14, 7) ])
    expect(described_class.new("method" => "pg_dump").last_due(Time.utc(2026, 12, 22))).to be_nil
  end

  it "says whose time it is to anyone in another zone" do
    schedule = described_class.new("at" => "02:00", "zone" => "America/New_York")
    expect(schedule).to have_attributes(words: "02:00 New York time", named: "02:00 New York time")
    Current.operator = Operator.new(time_zone: "America/New_York")
    expect(schedule).to have_attributes(words: "02:00", named: "02:00 New York time")
    expect(described_class.new("at" => "02:00").words).to eq("02:00 UTC")
  end

  it "takes a zone only once main's backup role does" do
    expect(described_class).not_to be_zoned
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    expect(described_class).to be_zoned
    allow(StoredCatalog).to receive(:catalog).and_raise(ServiceCatalog::Invalid)
    expect(described_class).not_to be_zoned
  end
end
