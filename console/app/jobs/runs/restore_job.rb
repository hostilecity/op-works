module Runs
  # A restore of one database on the instance's VM (P5-RUNS, FR-5.4, AC-5.1; ansible/restore.yml). pgBackRest restores
  # to its newest backup or to a chosen UTC time, into a scratch server, and the database is copied from there; for
  # pg_dump the worker downloads and decrypts the database's newest dump first.
  #
  # mode new (the default): into a new database beside the original, never over one that exists, owned by the app's
  # user. mode replace (SERVICE-TABS-POSTGRES, after a typed name and a new code): the copy is made beside it
  # as <database>_restoring while the app runs; then the original's connection limit goes to 0, which refuses every role
  # but superusers without touching its grants (the app is down), a full backup of the method in use is taken, and the
  # original is renamed <database>_before_<time>, kept refusing connections, as the copy takes its name.
  class RestoreJob < RunJob
    include BackupWork

    job_type "restore"
    READS_REPORTS = true
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :database, :identifier
    parameter :into, :identifier, optional: true # <database>_restored when not given
    parameter :time, :utc_time, optional: true
    parameter :mode, :choice, in: %w[new replace], optional: true # new when not given
    validate_parameters do |values|
      next { "into" => "is chosen by the console when replacing" } if values["mode"] == "replace" && values["into"]

      { "into" => "must differ from the database restored" } if values["into"] == values["database"]
    end
    NO_BACKUP = "OP_WORKS_RESTORE_NO_BACKUP".freeze
    UNLISTED = "OP_WORKS_RESTORE_UNLISTED".freeze
    EXISTS = "OP_WORKS_RESTORE_EXISTS".freeze
    DROPPED = "OP_WORKS_RESTORE_DROPPED".freeze
    STOPPED = "OP_WORKS_RESTORE_STOPPED".freeze
    NOT_REPLACED = "OP_WORKS_RESTORE_NOT_REPLACED".freeze
    # A Replace runs the restore, then the full backup (the play gives it 6 hours), then the swap, in one play: its
    # timeout allows all three, and the play, told the deadline, cuts the app off only when the backup and the swap still
    # fit before it, so the worker never stops Ansible part-way with the app cut off; the lock outlasts it.
    ANSIBLE_TIMEOUT = 5.hours
    REPLACE_TIMEOUT = ANSIBLE_TIMEOUT + 6.hours + 30.minutes
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: REPLACE_TIMEOUT + 1.hour
    BUSY = "OP_WORKS_RESTORE_BUSY ".freeze
    NO_TIME = "OP_WORKS_RESTORE_NO_TIME".freeze

    # Why a Replace can't run on the instance, or nil: it cuts the app off from its database, which on the console's own
    # instance is the one the worker doing it uses. A restore into a new database is fine there.
    def self.replace_refusal(tenant, name)
      "#{name} runs this console: replacing its database would cut the console off." if MoveRequest.console_named?(tenant, name)
    end

    def execute(run, log)
      tenant, name, database, into, time, mode = run.parameters.values_at("tenant", "instance", "database", "into", "time", "mode")
      DataMoveHold.refusal(tenant, name, stopped: true)&.then { raise Runs::Failure.new("refused", _1) }
      replace = mode == "replace"
      refusal = self.class.replace_refusal(tenant, name) if replace
      raise Runs::Failure.new("refused", "#{refusal} Nothing was replaced") if refusal

      @timeout = REPLACE_TIMEOUT if replace
      into = replace ? "#{database.first(53)}_restoring" : (into || "#{database}_restored".first(63))
      keep = "#{database.first(43)}_before_#{Time.current.utc.strftime('%Y%m%d%H%M')}" if replace
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        inputs = backup_inputs!
        raise Runs::Failure.new("refused", "a point-in-time restore needs pgBackRest; #{name} backs up with pg_dump") if time && inputs["method"] != "pgbackrest"
        raise Runs::Failure.new("refused", "#{database} isn't one of #{name}'s backed-up databases (#{inputs['databases'].join(', ')})") unless inputs["databases"].include?(database)

        refuse_past_archive!(tenant, name, time) if time

        env = { "OP_WORKS_RESTORE_DATABASE" => database, "OP_WORKS_RESTORE_INTO" => into, "OP_WORKS_RESTORE_TIME" => time.to_s,
                "OP_WORKS_RESTORE_MODE" => replace ? "replace" : "new", "OP_WORKS_RESTORE_KEEP" => keep.to_s }
        env["OP_WORKS_RESTORE_DUMPS"] = fetch_dumps(log, workspace, [ database ]).to_s if inputs["method"] == "pg_dump"
        # The play's deadline is this command's: it refuses to cut the app off when the backup can't fit before it.
        env["OP_WORKS_RESTORE_DEADLINE"] = (Time.current + REPLACE_TIMEOUT).to_i.to_s if replace
        recap = playbook(log, workspace, host, env, check: false, file: "restore.yml")
        refuse_for_room!(run) unless recap&.finished?
        raise Runs::Failure.new("check_failed", unfinished(run, recap, name, into, database, keep, time)) unless recap&.finished?

        from = time ? " as at #{time} UTC" : " from its newest backup"
        summary = "Restored #{database} into #{into} on #{name}#{from}. Check it, then point the app at it or copy what you need."
        if replace
          summary = "Replaced #{database} on #{name} with its backup#{from}, after a full backup. The database it replaced is kept as #{keep}, " \
                    "taking no connections: drop it once the app is right."
        end
        run.update_columns(summary:)
        log.console(summary)
      end
    end

    private

    def ansible_timeout = @timeout || super

    # The newest archived WAL the last backup check saw: a later target would stop recovery short (review R160-3).
    def refuse_past_archive!(tenant, name, time)
      archived = BackupCheck.latest(tenant, name, "status")&.details&.dig("last_archived_at")
      return unless archived && Time.find_zone("UTC").parse(time) > Time.zone.parse(archived)

      raise Runs::Failure.new("refused", "#{time} UTC is after the newest archived WAL (#{Time.zone.parse(archived).utc.to_fs(:db)} UTC, at the last backup check): choose an earlier time, or check backups first")
    end

    # What the play's markers say happened to the new database: it existed already, was dropped, or may be left.
    def unfinished(run, recap, name, into, database, keep, time)
      return "There is no backup from before #{time} UTC. Nothing was made or changed." if play_messages(run, NO_BACKUP).any?
      return "pgBackRest's list of backups couldn't be read. Nothing was made or changed." if play_messages(run, UNLISTED).any?

      reached = recap ? ": #{recap.unreachable} unreachable, #{recap.failed} failed" : ""
      if (busy = play_messages(run, BUSY).last)
        unit, since = JSON.parse(busy.delete_prefix(BUSY))
        running = since.to_i.positive? ? "#{unit}, started #{Time.zone.at(since.to_i).utc.strftime('%-d %b %H:%M')} UTC" : unit
        return "A backup is running (#{running}): nothing was replaced. Try again once it ends; the restored copy is kept as #{into}." if play_messages(run, NOT_REPLACED).any?

        return "A backup is running (#{running}): nothing was made or changed. Try again once it ends."
      end
      if play_messages(run, EXISTS).any?
        return "A database named #{into} or #{keep} exists on #{name}: drop it first. Nothing was made or changed." if keep

        return "A database named #{into} exists on #{name}: choose another name. Nothing was made or changed."
      end
      if play_messages(run, NO_TIME).any?
        return "The restore took too long to leave time for the full backup before the run's deadline: nothing was replaced, " \
               "#{database} was never cut off, and the restored copy is kept as #{into}."
      end
      return "Nothing was replaced#{reached}: #{database} takes connections as before, and the restored copy is kept as #{into}." if play_messages(run, NOT_REPLACED).any?
      if play_messages(run, STOPPED).any?
        return "The replace stopped part-way#{reached}, after #{database} stopped taking connections: follow the runbook to finish or undo it " \
               "(docs/runbooks/console-setup.md)."
      end
      return "The restore didn't finish#{reached}; the new database #{into} was dropped." if play_messages(run, DROPPED).any?

      "The restore didn't finish#{reached}. If #{into} was made on #{name}, drop it by hand (docs/runbooks/console-setup.md)."
    end
  end
end
