require "rails_helper"

# The PostgreSQL tab's read (SERVICE-TABS-POSTGRES): what it keeps, what maintenance may name, and the SQL the play runs,
# here run against the suite's own database: a session's statement leaves the server with every literal replaced.
RSpec.describe PostgresRead do
  let(:sql) { Rails.root.join("../ansible/sql") }
  let(:secret) { "hunter2-literal-secret" }

  def read(data) = described_class.new(tenant: "fleet", name: "fleet", read_at: Time.current, data:)

  describe PostgresRead::Redact do
    it "replaces every literal with $1, $2... in order, comments first, and keeps names, placeholders and keywords" do
      {
        "SELECT * FROM users WHERE email = 'a@b.c' AND id = 42" => "SELECT * FROM users WHERE email = $1 AND id = $2",
        "UPDATE t1 SET n = n + 1.5e3, s = E'it\\'s #{'x'}' WHERE id = $1" => "UPDATE t1 SET n = n + $1, s = $2 WHERE id = $1",
        "SELECT 'it''s' /* user 'bob' */ -- token 'abc'\n, x" => "SELECT $1    \n, x",
        "SELECT $$#{'body'} with 'quotes'$$ FROM t" => "SELECT $1",
        "SELECT 'cut off at the end" => "SELECT $1",
        "SELECT U&'d\\0061t', X'1F', .5" => "SELECT $1, $2, $3"
      }.each { |statement, shown| expect(described_class.(statement)).to eq(shown) }
      expect(described_class.("x" * 500).length).to eq(300)
      expect(described_class.(nil)).to eq("")
    end
  end

  it "says the version, a newer minor of the same major, and what maintenance may name" do
    found = read("server" => { "version" => "17.6 (Debian 17.6-1.pgdg13+1)", "started_at" => 1_765_000_000 }, "latest_version" => "17.7",
                 "databases" => [ { "name" => "app", "bytes" => 10 }, { "name" => "app_queue", "bytes" => 5 } ],
                 "largest" => [ { "database" => "app", "schema" => "public", "table" => "jobs" } ], "dead" => [ { "database" => "app_queue", "schema" => "public", "table" => "q" } ],
                 "bloat" => [ { "database" => "app", "schema" => "public", "index" => "i", "table" => "jobs" } ],
                 "sessions" => [ { "pid" => 7, "state" => "idle in transaction (aborted)" }, { "pid" => 8, "state" => "active" } ])
    expect([ found.version, found.newer_version, found.started_at, found.total_bytes, found.findings ]).to eq([ "17.6", "17.7", Time.zone.at(1_765_000_000), 15, 5 ])
    expect([ found.database?("app"), found.database?("postgres"), found.table?("app", "public", "jobs"), found.table?("app_queue", "public", "q"), found.table?("app", "public", "q") ])
      .to eq([ true, false, true, true, false ])
    expect([ found.index?("app", "public", "i"), found.index?("app", "x", "i"), found.index("app", "public", "i")["table"], found.table("app", "public", "jobs")["table"] ]).to eq([ true, false, "jobs", "jobs" ])
    expect([ found.idle_session(7)&.dig("pid"), found.idle_session(8), found.long_queries.map { _1["pid"] } ]).to eq([ 7, nil, [ 8 ] ])
    expect([ found.database("app")["bytes"], found.unused, found.errors_by_database ]).to eq([ 10, [], {} ])

    { "17.6" => nil, "17.5" => nil, "18.1" => nil, "" => nil, "seventeen" => nil, "17.10" => "17.10" }.each do |latest, newer|
      expect(read("server" => { "version" => "17.6" }, "latest_version" => latest).newer_version).to eq(newer)
    end
    expect(read({}).then { [ _1.version, _1.newer_version, _1.started_at ] }).to eq([ nil, nil, nil ])
    expect(read({}).tap { _1.read_at = 3.hours.ago }.stale?).to be(true)
  end

  describe "the read's SQL (ansible/sql/)" do
    let(:connection) { ActiveRecord::Base.connection }

    it "reads the server, every literal of a session's statement replaced on the server, in the shape the job keeps" do
      other = PG.connect(**connection.raw_connection.conninfo_hash.compact.except(:fallback_application_name).merge(application_name: "spec-app"))
      other.exec("BEGIN")
      other.exec("SELECT count(*) FROM operators WHERE email = '#{secret}@example.com' AND id > 42")
      sleep 0.2
      connection.execute("SET LOCAL op_works.long_after = '0'")
      text = connection.select_value(sql.join("postgres_read_server.sql").read)
      expect(text).not_to include(secret)
      server = JSON.parse(text)
      session = server["sessions"].find { _1[2] == "spec-app" }
      expect(session.values_at(3, 5)).to eq([ "idle in transaction", "SELECT count(*) FROM operators WHERE email = $1 AND id > $2" ])
      expect(session[6]).to eq(connection.select_value("SELECT extract(epoch FROM backend_start)::bigint FROM pg_stat_activity WHERE application_name = 'spec-app'"))
      expect(server).to include("version_num" => connection.select_value("SHOW server_version_num").to_i, "data_checksums" => a_string_matching(/\A(on|off)\z/))
      expect(server["databases"].map(&:first)).to include(connection.current_database)

      kept = Runs::PostgresReadJob.new.send(:server_data, server)
      expect(kept["sessions"].find { _1["application"] == "spec-app" }["statement"]).to eq("SELECT count(*) FROM operators WHERE email = $1 AND id > $2")
    ensure
      other&.close
    end

    it "reads a database's tables and indexes in the shape the job keeps" do
      database = JSON.parse(connection.select_value(sql.join("postgres_read_database.sql").read))
      expect(database).to include("database" => connection.current_database, "tables" => be_positive)
      expect(database["largest"].size).to eq(6)
      kept = Runs::PostgresReadJob.new.send(:databases_data, [ database ])
      expect(kept["largest"].map { _1.keys.sort }.uniq).to eq([ %w[autoanalyze autovacuum bytes database dead live rows schema table] ])
      expect(kept.slice("dead", "bloat", "unused").values).to all(be_an(Array))
    end
  end
end
