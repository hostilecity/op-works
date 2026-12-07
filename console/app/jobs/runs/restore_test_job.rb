module Runs
  # A restore test of one instance's newest backup (P5-RUNS, FR-5.4, AC-5.1), on its own VM (ansible/restore_test.yml):
  # pgBackRest restores into a scratch data folder; for pg_dump the worker downloads each database's newest dump with
  # the reader key and decrypts it with the age identity, and the play restores them into a scratch postgres. Each
  # database's tables, and the policy's chosen tables' rows, are counted. The scratch server has no network, never
  # archives WAL, and is removed whatever happened. Weekly (RestoreTestsJob) and on demand.
  class RestoreTestJob < RunJob
    include BackupWork

    job_type "restore_test"
    NEEDED = %w[github vm_access].freeze
    parameter :project, :project
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { Run.find(run_id).then { "ansible:#{_1.project}:#{_1.parameters['instance']}" } }, duration: 12.hours
    # Downloads, age and the play together stay under the lock's duration (review R158-9).
    ANSIBLE_TIMEOUT = 5.hours

    MARKER = "OP_WORKS_RESTORE_TEST ".freeze

    def execute(run, log)
      project, name = run.parameters.values_at("project", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, project, name)
        inputs = backup_inputs!
        env = inputs["method"] == "pg_dump" ? { "OP_WORKS_RESTORE_DUMPS" => fetch_dumps(log, workspace, name, inputs["databases"]).to_s } : {}
        recap = playbook(log, workspace, host, env, check: false, file: "restore_test.yml")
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
      record!(run, "failed", nil, summary: e.is_a?(Runs::Failure) ? e.message.upcase_first : "The restore test stopped on an error.")
      raise
    end

    private

    # Each database's newest dump, downloaded and decrypted into the workspace, which is removed with the run.
    def fetch_dumps(log, workspace, instance, databases)
      reader = bucket_reader(log)
      dumps = latest_dumps(reader, instance, databases)
      missing = dumps.select { |_, dump| dump.nil? }.keys
      raise Runs::Failure.new("refused", "no dump to test for #{missing.join(', ')}") if missing.any?

      identity = workspace.join("age-identity")
      File.write(identity, "#{@bundle.fetch('age_identity')}\n", perm: 0o600)
      plain = workspace.join("dumps").tap { FileUtils.mkdir_p(_1, mode: 0o700) }
      dumps.each do |db, dump|
        encrypted = workspace.join("#{db}.dump.age")
        log.console("Downloading #{dump.name} (#{dump.bytes} bytes).")
        reader.download(dump.name, to: encrypted)
        command(log, timeout: self.class::ANSIBLE_TIMEOUT).run([ "age", "--decrypt", "--identity", identity.to_s, "--output", plain.join("#{db}.dump").to_s, encrypted.to_s ],
                                                                chdir: workspace.to_s)
        FileUtils.rm_f(encrypted)
      end
      plain
    rescue Integrations::BackupBucket::Reader::Refused, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the Backup bucket couldn't be read: #{e.message}")
    end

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
      BackupCheck.create!(project: run.project, name: run.parameters.fetch("instance"), kind: "restore_test", run:, state:, backup_method: method,
                          checked_at: Time.current, **values)
    end
  end
end
