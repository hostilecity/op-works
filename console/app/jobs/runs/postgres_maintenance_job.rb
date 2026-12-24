module Runs
  # PostgreSQL maintenance on one instance (SERVICE-TABS-POSTGRES), from the PostgreSQL tab's Hygiene items, confirmed
  # first: ansible/postgres_maintenance.yml from main, limited to its host. psql runs inside the container as the
  # server's superuser over its socket, so no password is passed.
  #   vacuum     VACUUM (ANALYZE, VERBOSE) a table, or the whole database without one; 2 hours at most.
  #   reindex    REINDEX ... CONCURRENTLY an index, or a table's indexes, refused without free disk for one more copy.
  #   terminate  pg_terminate_backend(pid) of a session still idle in a transaction, named by its pid, database and
  #              backend start together, so a pid reused since the read is never ended.
  # Every name is one the instance's last read listed (PostgresRead), checked again here, and only while that read is
  # under two hours old: no free text reaches SQL.
  class PostgresMaintenanceJob < RunJob
    include AnsibleWork

    job_type "postgres_maintenance"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    ACTIONS = %w[vacuum reindex terminate].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :action, :choice, in: ACTIONS
    parameter :database, :identifier
    parameter :schema, :identifier, optional: true
    parameter :table, :identifier, optional: true
    parameter :index, :identifier, optional: true
    parameter :pid, :count, optional: true
    parameter :started, :count, optional: true # the session's backend start, Unix time
    validate_parameters do |values|
      case values["action"]
      when "vacuum" then ({ "index" => "isn't a VACUUM's" } if values["index"]) || ({ "pid" => "isn't a VACUUM's" } if values["pid"])
      when "reindex" then ({ "table" => "or an index, not both or neither" } if values["table"].nil? == values["index"].nil?) || ({ "pid" => "isn't a reindex's" } if values["pid"])
      else ({ "pid" => "and started are required" } unless values["pid"] && values["started"]) || ({ "table" => "isn't ending a session's" } if values["table"] || values["index"])
      end
    end
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 3.hours
    ANSIBLE_TIMEOUT = (2.hours + 30.minutes)
    MARKER = "OP_WORKS_PG_MAINTENANCE ".freeze

    # Why the last read doesn't allow these parameters, or nil: what the tab offers and the job checks again.
    def self.refusal(read, values)
      return "PostgreSQL hasn't been read yet: press Refresh first." unless read
      return "The last read is from #{read.read_at.utc.strftime('%-d %b %H:%M UTC')}, over two hours ago: press Refresh first." if read.stale?
      # A session may be in any database, the server's own too: its pid is what's checked.
      return "#{values['database']} isn't a database the last read listed." unless values["action"] == "terminate" || read.database?(values["database"])

      schema = values["schema"] || "public"
      case values["action"]
      when "vacuum"
        "#{values['table']} isn't a table the last read listed." if values["table"] && !read.table?(values["database"], schema, values["table"])
      when "reindex"
        if values["index"] then ("#{values['index']} isn't an index the last read listed." unless read.index?(values["database"], schema, values["index"]))
        elsif read.bloat.none? { _1.values_at("database", "schema", "table") == [ values["database"], schema, values["table"] ] } && !read.table?(values["database"], schema, values["table"])
          "#{values['table']} isn't a table the last read listed."
        end
      else
        session = read.idle_session(values["pid"])
        return unquotable(session) if session && !session["database"].to_s.match?(Runs::Parameters::IDENTIFIER)
        "Session #{values['pid']} isn't one the last read listed idle in a transaction." unless session && session.values_at("database", "started") == values.values_at("database", "started")
      end
    end

    # A session in a database whose name the console can't check and quote (a quoted, mixed-case name): ended by hand.
    # The command matches the same session the console would: its pid, its backend start and still idle in a
    # transaction, so a pid reused since the read is left alone. Both numbers are checked as whole numbers first.
    def self.unquotable(session)
      head = "Session #{session['pid']} is in #{session['database'].to_s.inspect}, a database name the console can't check and quote, so it can't end it."
      pid, started = Integer(session["pid"]), Integer(session["started"])
      raise ArgumentError unless pid.positive? && started.positive?

      "#{head} End it by hand: docker exec -u postgres postgres psql -c \"SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid = #{pid} " \
        "AND extract(epoch FROM backend_start)::bigint = #{started} AND state LIKE 'idle in transaction%'\"."
    rescue ArgumentError, TypeError
      "#{head} Refresh, and end it by hand with pg_terminate_backend if it is still idle in a transaction."
    end

    def self.title(values)
      case values["action"]
      when "vacuum" then "VACUUM ANALYZE #{values['table'] || "the whole of #{values['database']}"}"
      when "reindex" then "Reindex #{values['index'] || values['table']} concurrently"
      else "End session #{values['pid']}"
      end
    end

    def execute(run, log)
      values = run.parameters
      tenant, name = values.values_at("tenant", "instance")
      refusal = DataMoveHold.refusal(tenant, name, stopped: true) || self.class.refusal(PostgresRead.find_by(tenant:, name:), values)
      raise Runs::Failure.new("refused", refusal) if refusal

      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        env = { "OP_WORKS_PG_ACTION" => values["action"], "OP_WORKS_PG_DATABASE" => values["database"], "OP_WORKS_PG_SCHEMA" => values["schema"].to_s,
                "OP_WORKS_PG_TABLE" => values["table"].to_s, "OP_WORKS_PG_INDEX" => values["index"].to_s, "OP_WORKS_PG_PID" => values["pid"].to_s,
                "OP_WORKS_PG_STARTED" => values["started"].to_s }
        recap = playbook(log, workspace, host, env, check: false, file: "postgres_maintenance.yml")
        refuse_for_room!(run) unless recap&.finished?
        raise Runs::Failure.new("check_failed", "#{self.class.title(values)} didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}: the log says why.") unless recap&.finished?

        summary = summarize(values, reported(run))
        run.update_columns(summary:)
        log.console(summary)
        Runs.read_postgres!(tenant:, name:, actor: Audit::SYSTEM)
      end
    end

    private

    def reported(run)
      message = play_messages(run, MARKER).last or raise Runs::Failure.new("error", "The play reported nothing.")
      report = JSON.parse(message.delete_prefix(MARKER))
      report.is_a?(Hash) ? report : raise(Runs::Failure.new("error", "The play's report isn't the shape postgres_maintenance.yml prints."))
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape postgres_maintenance.yml prints.")
    end

    def summarize(values, report)
      case values["action"]
      when "vacuum"
        "#{self.class.title(values)}: dead rows #{dead_pct(report['before'])} → #{dead_pct(report['after'])}."
      when "reindex"
        "#{self.class.title(values)}: #{size(report['before'])} → #{size(report['after'])}."
      else
        raise Runs::Failure.new("refused", "Session #{values['pid']} is no longer idle in a transaction: nothing was ended.") unless report["ended"] == true

        "Ended session #{values['pid']}: its transaction was rolled back."
      end
    end

    def dead_pct(pair)
      live, dead = Array(pair).map(&:to_i)
      total = live + dead
      total.zero? ? "0%" : "#{(100.0 * dead / total).round(1).to_s.delete_suffix('.0')}%"
    end

    def size(bytes) = ActiveSupport::NumberHelper.number_to_human_size(bytes.to_i)
  end
end
