module Runs
  # The PostgreSQL tab's read of one instance (SERVICE-TABS-POSTGRES, FR-4.2): ansible/postgres_read.yml from main,
  # limited to its host, read-only. psql runs inside the container as the server's superuser over its socket, so the
  # run is given no password and prints none, and every literal of a session's statement is replaced on the server.
  # Keeps what the play reported, checked for its shape, as the instance's PostgresRead. Hourly (PostgresReadsJob) and
  # from the tab's Refresh.
  class PostgresReadJob < RunJob
    include AnsibleWork

    job_type "postgres_read"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    SERVER = "OP_WORKS_POSTGRES_SERVER ".freeze
    DATABASE = "OP_WORKS_POSTGRES_DATABASE ".freeze
    IMAGE = "OP_WORKS_POSTGRES_IMAGE ".freeze
    LARGEST = 6
    SHAPE = "The play's report isn't the shape postgres_read.yml prints.".freeze

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, {}, check: false, file: "postgres_read.yml")
        raise Runs::Failure.new("check_failed", "The read didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}.") unless recap&.finished?

        read = PostgresRead.record!(run, data(run))
        found = read.findings.zero? ? "nothing" : read.findings
        summary = "PostgreSQL #{read.version}: #{read.databases.size} #{read.databases.one? ? 'database' : 'databases'}, #{found} to look at."
        summary += " Not read: #{read.errors_by_database.keys.join(', ')}." if read.errors_by_database.any?
        run.update_columns(summary:)
        log.console(summary)
      end
    end

    private

    def data(run)
      server = parse(play_messages(run, SERVER).last&.delete_prefix(SERVER)) or raise Runs::Failure.new("error", "The play reported no server.")
      databases = play_messages(run, DATABASE).map { parse(_1.delete_prefix(DATABASE)) }
      latest = play_messages(run, IMAGE).last&.then { parse(_1.delete_prefix(IMAGE)) }
      shaped = server_data(server).merge(databases_data(databases))
      shaped.merge("latest_version" => (latest if latest.is_a?(String) && latest.match?(/\A\d+\.\d+\z/)))
    end

    def parse(text)
      text && JSON.parse(text)
    rescue JSON::ParserError
      shape!(false)
    end

    def server_data(server)
      shape!(server.is_a?(Hash) && server["version"].is_a?(String) && server["databases"].is_a?(Array) && server["sessions"].is_a?(Array))
      facts = server.slice("version", "version_num", "started_at", "connections", "max_connections", "data_checksums", "password_encryption")
      shape!(facts.except("version", "data_checksums", "password_encryption").values.all? { _1.nil? || _1.is_a?(Integer) })
      databases = server["databases"].map { |row| shape!(row.is_a?(Array) && identifier?(row[0]) && row[1].is_a?(Integer)) && { "name" => row[0], "bytes" => row[1] } }
      { "server" => facts, "databases" => databases, "sessions" => server["sessions"].map { session(_1) } }
    end

    def session(row)
      shape!(row.is_a?(Array) && row.size == 7 && row[0].is_a?(Integer) && row[4].is_a?(Integer) && row[6].is_a?(Integer))
      pid, database, application, state, seconds, statement, started = row
      { "pid" => pid, "database" => database.to_s.first(63), "application" => application.to_s.first(63), "state" => state.to_s.first(40), "seconds" => seconds, "statement" => PostgresRead::Redact.(statement), "started" => started }
    end

    def databases_data(databases)
      found = { "tables" => {}, "errors" => {}, "largest" => [], "dead" => [], "bloat" => [], "unused" => [] }
      databases.each do |db|
        shape!(db.is_a?(Hash) && identifier?(db["database"]))
        if db.key?("error")
          found["errors"][db["database"]] = db["error"].to_s.first(200)
          next
        end

        found["tables"][db["database"]] = { "count" => db["tables"].to_i, "stats_reset" => db["stats_reset"] }
        rows(db, "largest", 8).each { |s, t, rows, bytes, live, dead, vac, ana| found["largest"] << { **at(db, s), "table" => t, "rows" => rows, "bytes" => bytes, "live" => live, "dead" => dead, "autovacuum" => vac, "autoanalyze" => ana } }
        rows(db, "dead", 6).each { |s, t, live, dead, vac, bytes| found["dead"] << { **at(db, s), "table" => t, "live" => live, "dead" => dead, "autovacuum" => vac, "bytes" => bytes } }
        rows(db, "bloat", 6).each { |s, i, t, bytes, extra, pct| found["bloat"] << { **at(db, s), "index" => i, "table" => t, "bytes" => bytes, "bloat_bytes" => extra, "bloat_pct" => pct.to_f } }
        rows(db, "unused", 4).each { |s, i, t, bytes| found["unused"] << { **at(db, s), "index" => i, "table" => t, "bytes" => bytes, "since" => db["stats_reset"] } }
      end
      found.merge("largest" => found["largest"].sort_by { -_1["bytes"].to_i }.first(LARGEST))
    end

    def at(db, schema) = { "database" => db["database"], "schema" => schema }

    NAMES = { "largest" => [ 0, 1 ], "dead" => [ 0, 1 ], "bloat" => [ 0, 1, 2 ], "unused" => [ 0, 1, 2 ] }.freeze

    # A section's rows, each with its numbers checked as numbers. One whose names aren't identifiers (a quoted, mixed-case
    # name) is left out: the console names only what it can check and quote.
    def rows(db, key, size)
      list = db[key]
      shape!(list.is_a?(Array) && list.all? { _1.is_a?(Array) && _1.size == size })
      names = NAMES.fetch(key)
      list.each { |row| shape!(row.each_with_index.all? { |value, i| names.include?(i) ? value.is_a?(String) : value.nil? || value.is_a?(Numeric) }) }
      list.select { |row| names.all? { identifier?(row[_1]) } }
    end

    # Names as Postgres makes them: the console acts only on ones it can quote and check (Runs::Parameters::IDENTIFIER).
    def identifier?(value) = value.is_a?(String) && value.match?(Runs::Parameters::IDENTIFIER)

    def shape!(ok) = ok || raise(Runs::Failure.new("error", SHAPE))
  end
end
