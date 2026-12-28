module Runs
  # A restore test of one instance's newest backup (P5-RUNS, FR-5.4, AC-5.1), on its own VM (ansible/restore_test.yml):
  # pgBackRest restores into a scratch data folder; for pg_dump the worker downloads each database's newest dump with
  # the reader key and decrypts it with the age identity, and the play restores them into a scratch postgres. Each
  # database's tables, and the policy's chosen tables' rows, are counted. The scratch server has no network, never
  # archives WAL, and is removed whatever happened. Weekly (RestoreTestsJob) and on demand.
  class RestoreTestJob < RunJob
    include BackupWork

    job_type "restore_test"
    READS_REPORTS = true
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 12.hours
    # Downloads, age and the play together stay under the lock's duration (review R158-9).
    ANSIBLE_TIMEOUT = 5.hours

    MARKER = "OP_WORKS_RESTORE_TEST ".freeze

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        inputs = backup_inputs!
        env = inputs["method"] == "pg_dump" ? { "OP_WORKS_RESTORE_DUMPS" => fetch_dumps(log, workspace, inputs["databases"]).to_s } : {}
        recap = playbook(log, workspace, host, env, check: false, file: "restore_test.yml")
        refuse_for_room!(run) unless recap&.finished?
        raise Runs::Failure.new("check_failed", "The restore test didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}.") unless recap&.finished?

        counts = reported(run)
        missing = Array(@hostvars["backup_agent_restore_tables"]) - counts.values.flat_map { _1[1].keys }
        summary = "Restored #{counts.size} #{counts.size == 1 ? 'database' : 'databases'} (#{inputs['method']}): " +
                  counts.map { |db, (tables, rows)| "#{db}, #{tables} tables#{rows.map { |table, n| ", #{table} #{n} rows" }.join}" }.join("; ") + "." +
                  (missing.any? ? " Not found in any database: #{missing.join(', ')}." : "")
        record!(run, "ok", inputs["method"], summary:, details: counts)
        run.update_columns(summary:)
        log.console(summary)
      end
    rescue Runs::Ended
      raise # cancelled or recovered: not a failed restore test (review R158-8)
    rescue StandardError => e
      record!(run, "failed", nil, summary: e.is_a?(Runs::Failure) ? masked(e.message).upcase_first : "The restore test stopped on an error.")
      raise
    end

    private

    def reported(run)
      message = play_messages(run, MARKER).last or raise Runs::Failure.new("error", "The play reported no counts.")
      counts = JSON.parse(message.delete_prefix(MARKER))
      ok = counts.is_a?(Hash) && counts.values.all? { _1.is_a?(Array) && _1.size == 2 && _1[0].is_a?(Integer) && _1[1].is_a?(Hash) }
      raise Runs::Failure.new("error", "The play's report isn't the shape restore_test.yml prints.") unless ok

      counts
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape restore_test.yml prints.")
    end

    def record!(run, state, method, **values)
      Instance.record_check(BackupCheck, tenant: run.root, name: run.parameters.fetch("instance"), kind: "restore_test", run:, state:, backup_method: method,
                            checked_at: Time.current, **values)
    end
  end
end
