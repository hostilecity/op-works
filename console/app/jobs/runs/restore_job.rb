module Runs
  # A restore into a new database beside the original (P5-RUNS, FR-5.4, AC-5.1), on the instance's VM
  # (ansible/restore.yml): never over a database that exists. pgBackRest restores to its newest backup or to a chosen
  # UTC time, into a scratch server, and the database is copied from there; for pg_dump the worker downloads and
  # decrypts the database's newest dump first. The new database belongs to the app's user. Replacing the original is
  # done by hand (docs/runbooks/console-setup.md), after checking the restored copy.
  class RestoreJob < RunJob
    include BackupWork

    job_type "restore"
    NEEDED = %w[github vm_access].freeze
    parameter :project, :project
    parameter :instance, :name
    parameter :database, :identifier
    parameter :into, :identifier
    parameter :time, :utc_time, optional: true
    validate_parameters do |values|
      { "into" => "must differ from the database restored" } if values["into"] == values["database"]
    end
    limits_concurrency to: 1, key: ->(run_id) { Run.find(run_id).then { "ansible:#{_1.project}:#{_1.parameters['instance']}" } }, duration: 12.hours
    ANSIBLE_TIMEOUT = 5.hours

    def execute(run, log)
      project, name, database, into, time = run.parameters.values_at("project", "instance", "database", "into", "time")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, project, name)
        inputs = backup_inputs!
        raise Runs::Failure.new("refused", "a point-in-time restore needs pgBackRest; #{name} backs up with pg_dump") if time && inputs["method"] != "pgbackrest"

        env = { "OP_WORKS_RESTORE_DATABASE" => database, "OP_WORKS_RESTORE_INTO" => into, "OP_WORKS_RESTORE_TIME" => time.to_s }
        env["OP_WORKS_RESTORE_DUMPS"] = fetch_dumps(log, workspace, name, [ database ]).to_s if inputs["method"] == "pg_dump"
        recap = playbook(log, workspace, host, env, check: false, file: "restore.yml")
        raise Runs::Failure.new("check_failed", "The restore didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}; the new database was dropped.") unless recap&.finished?

        summary = "Restored #{database} into #{into} on #{name}#{time ? " as at #{time} UTC" : ' from its newest backup'}. Check it, then point the app at it or copy what you need."
        run.update_columns(summary:)
        log.console(summary)
      end
    end
  end
end
