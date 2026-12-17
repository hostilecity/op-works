require "rails_helper"

# The PostgreSQL tab's words (SERVICE-TABS-POSTGRES): counts, times, the next backup by each schedule, the "full in"
# estimate, and each recent run's title.
RSpec.describe PostgresHelper do
  let(:now) { Time.utc(2026, 12, 16, 14, 2) } # a Wednesday

  def sizes(*bytes, capacity: 100) = SizeSample::Series.new(kind: "filesystem", subject: "/", samples: bytes.each_with_index.map { |b, i| SizeSample.new(bytes: b, capacity:, taken_at: now - (bytes.size - 1 - i).weeks) })

  it "says rows, durations and days as the tab shows them" do
    expect([ 48, 48_112, 642_000, 1_240_000, 3_000_000 ].map { helper.pg_rows(_1) }).to eq([ "48", "48 k", "642 k", "1.24 M", "3 M" ])
    expect([ 40, 60, 372, 2460, 3600, 4380 ].map { helper.pg_duration(_1) }).to eq([ "40 s", "1 min", "6 min 12 s", "41 min", "1 h", "1 h 13 min" ])
    expect([ now - 1.hour, now - 1.day, now - 3.days, now + 1.day ].map { helper.pg_day(_1, now:) }).to eq([ "today 13:02 UTC", "yesterday 14:02 UTC", "Sun 13 Dec 14:02 UTC", "tomorrow 14:02 UTC" ])
    travel_to(now) { expect([ (now - 1.day).to_i, nil ].map { helper.pg_when(_1, now:) }).to eq([ "Yesterday 14:02", "Never" ]) }
    expect(helper.pg_dead_pct(0, 0)).to eq(0.0)
  end

  it "finds the next backup by each schedule" do
    expect(helper.pg_next_backup({ "method" => "pgbackrest", "at" => "02:00" }, now:)).to eq([ Time.utc(2026, 12, 17, 2), "differential" ])
    expect(helper.pg_next_backup({ "method" => "pgbackrest", "at" => "02:00" }, now: Time.utc(2026, 12, 19, 3))).to eq([ Time.utc(2026, 12, 20, 2), "full" ])
    expect(helper.pg_next_backup({ "method" => "pg_dump", "interval" => "daily", "at" => "15:00" }, now:)).to eq([ Time.utc(2026, 12, 16, 15), "pg_dump" ])
    expect(helper.pg_next_backup({ "method" => "pg_dump", "interval" => "weekly", "at" => "03:00" }, now:)).to eq([ Time.utc(2026, 12, 20, 3), "pg_dump" ])
    expect(helper.pg_next_backup({ "method" => "pg_dump", "interval" => "monthly", "at" => "03:00" }, now:)).to eq([ Time.utc(2027, 1, 1, 3), "pg_dump" ])
  end

  it "estimates when the disk fills, and finds the disk that holds the data" do
    expect(helper.pg_full_in(sizes(50), now:)).to eq("not estimated yet: that needs a week of samples")
    expect(helper.pg_full_in(sizes(50, 50), now:)).to eq("not filling: it isn't growing")
    expect(helper.pg_full_in(sizes(10, 120), now:)).to eq("full now")
    expect(helper.pg_full_in(sizes(50, 60), now:)).to eq("full in 28 days")
    disks = [ SizeSample::Series.new(kind: "filesystem", subject: "/", samples: []), SizeSample::Series.new(kind: "filesystem", subject: "/opt", samples: []),
              SizeSample::Series.new(kind: "filesystem", subject: "/boot", samples: []), SizeSample::Series.new(kind: "database", subject: "/opt/postgres", samples: []) ]
    expect(helper.pg_data_disk(disks).subject).to eq("/opt")
    expect([ helper.pg_backed_up?(nil, "x"), helper.pg_backed_up?({ "method" => "pg_dump", "databases" => %w[x] }, "y") ]).to eq([ false, false ])
  end

  it "titles each run the tab lists" do
    run = ->(job_type, parameters = {}) { Run.new(job_type:, parameters:) }
    expect([ run.("postgres_maintenance", "action" => "terminate", "pid" => 7), run.("postgres_maintenance", "action" => "reindex", "table" => "jobs"),
             run.("postgres_upgrade"), run.("backup_now"), run.("restore", "database" => "app"), run.("restore", "database" => "app", "mode" => "replace"),
             run.("restore_test") ].map { helper.pg_run_title(_1) })
      .to eq([ "End session 7", "Reindex jobs concurrently", "Minor upgrade", "Back up now", "Restore app", "Replace app", "Restore test" ])
  end
end
