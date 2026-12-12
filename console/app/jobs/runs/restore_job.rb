module Runs
  # A restore into a new database beside the original (P5-RUNS, FR-5.4, AC-5.1), on the instance's VM
  # (ansible/restore.yml): never over a database that exists. pgBackRest restores to its newest backup or to a chosen
  # UTC time, into a scratch server, and the database is copied from there; for pg_dump the worker downloads and
  # decrypts the database's newest dump first. The new database belongs to the app's user. Replacing the original is
  # done by hand (docs/runbooks/console-setup.md), after checking the restored copy.
  class RestoreJob < RunJob
    include BackupWork

    job_type "restore"
    READS_REPORTS = true
    NEEDED = %w[github vm_access].freeze
    parameter :project, :project
    parameter :instance, :name
    parameter :database, :identifier
    parameter :into, :identifier, optional: true # <database>_restored when not given
    parameter :time, :utc_time, optional: true
    validate_parameters do |values|
      { "into" => "must differ from the database restored" } if values["into"] == values["database"]
    end
    EXISTS = "OP_WORKS_RESTORE_EXISTS".freeze
    DROPPED = "OP_WORKS_RESTORE_DROPPED".freeze
    limits_concurrency to: 1, key: ->(run_id) { Run.find(run_id).then { "ansible:#{_1.project}:#{_1.parameters['instance']}" } }, duration: 12.hours
    ANSIBLE_TIMEOUT = 5.hours

    def execute(run, log)
      project, name, database, into, time = run.parameters.values_at("project", "instance", "database", "into", "time")
      into ||= "#{database}_restored".first(63)
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, project, name)
        inputs = backup_inputs!
        raise Runs::Failure.new("refused", "a point-in-time restore needs pgBackRest; #{name} backs up with pg_dump") if time && inputs["method"] != "pgbackrest"
        raise Runs::Failure.new("refused", "#{database} isn't one of #{name}'s backed-up databases (#{inputs['databases'].join(', ')})") unless inputs["databases"].include?(database)

        refuse_past_archive!(project, name, time) if time

        env = { "OP_WORKS_RESTORE_DATABASE" => database, "OP_WORKS_RESTORE_INTO" => into, "OP_WORKS_RESTORE_TIME" => time.to_s }
        env["OP_WORKS_RESTORE_DUMPS"] = fetch_dumps(log, workspace, name, [ database ]).to_s if inputs["method"] == "pg_dump"
        recap = playbook(log, workspace, host, env, check: false, file: "restore.yml")
        raise Runs::Failure.new("check_failed", unfinished(run, recap, name, into)) unless recap&.finished?

        summary = "Restored #{database} into #{into} on #{name}#{time ? " as at #{time} UTC" : ' from its newest backup'}. Check it, then point the app at it or copy what you need."
        run.update_columns(summary:)
        log.console(summary)
      end
    end

    private

    # The newest archived WAL the last backup check saw: a later target would stop recovery short (review R160-3).
    def refuse_past_archive!(project, name, time)
      archived = BackupCheck.latest(project, name, "status")&.details&.dig("last_archived_at")
      return unless archived && Time.find_zone("UTC").parse(time) > Time.zone.parse(archived)

      raise Runs::Failure.new("refused", "#{time} UTC is after the newest archived WAL (#{Time.zone.parse(archived).utc.to_fs(:db)} UTC, at the last backup check): choose an earlier time, or check backups first")
    end

    # What the play's markers say happened to the new database: it existed already, was dropped, or may be left.
    def unfinished(run, recap, name, into)
      reached = recap ? ": #{recap.unreachable} unreachable, #{recap.failed} failed" : ""
      return "A database named #{into} exists on #{name}: choose another name. Nothing was made or changed." if play_messages(run, EXISTS).any?
      return "The restore didn't finish#{reached}; the new database #{into} was dropped." if play_messages(run, DROPPED).any?

      "The restore didn't finish#{reached}. If #{into} was made on #{name}, drop it by hand (docs/runbooks/console-setup.md)."
    end
  end
end
