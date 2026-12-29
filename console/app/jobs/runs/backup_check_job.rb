module Runs
  # The state of one instance's backups (P5-RUNS, FR-5.4, AC-5.3): ansible/backups.yml reads the host's backup timers
  # and their last results, and for pgBackRest its repository's backups and WAL archiving; for pg_dump the bucket's
  # newest dump of each database, read with the reader key. Records a BackupCheck: ok, waiting (no backup yet), or
  # problem, with each problem in words. Daily (BackupChecksJob) and on demand. Read-only.
  class BackupCheckJob < RunJob
    include BackupWork

    job_type "backup_check"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    MARKER = "OP_WORKS_BACKUPS ".freeze
    READS_REPORTS = true
    # How old a policy's newest backup may be, at most, before it is overdue, whatever its last run was due: its interval
    # and a margin for a late run. A schedule in a zone has an hour more, for the night when the clocks go back.
    ALLOWED_AGE = { "daily" => 26.hours, "weekly" => 8.days, "monthly" => 32.days, "pgbackrest" => 26.hours }.freeze
    TIMERS = { "pg_dump" => %w[op-works-backup.timer], "pgbackrest" => %w[op-works-backup-full.timer op-works-backup-diff.timer] }.freeze

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        inputs = backup_inputs!
        @deadline = BackupDeadline.new(tenant:, name:, inputs:)
        reader = bucket_reader(log) if inputs["method"] == "pg_dump"
        recap = playbook(log, workspace, host, {}, check: false, file: "backups.yml")
        raise Runs::Failure.new("check_failed", "The backup check didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}.") unless recap&.finished?

        report = reported(run)
        @running = running?(report, inputs["method"])
        problems = unit_problems(report, inputs["method"])
        found = inputs["method"] == "pg_dump" ? pg_dump_state(reader, inputs) : pgbackrest_state(report, inputs)
        problems.concat(found[:problems])
        state = problems.any? ? "problem" : (found[:last] ? "ok" : "waiting")
        summary = summarize(state, inputs["method"], found[:last], problems)
        record!(run, state, inputs["method"], summary:, problems:, details: found[:details], last_backup_at: found[:last])
        run.update_columns(summary:)
        log.console(summary)
      end
    rescue Runs::Ended
      raise # cancelled or recovered: not a finding about the backups (review R158-8)
    rescue StandardError
      record!(run, "failed", nil, summary: "The backup check couldn't finish.")
      raise
    end

    # A rotation of the console's key waits for the check of its backup.
    def perform(_run_id) = super.tap { ConsoleKeyRotation.go_on_later! }

    private

    def reported(run)
      message = play_messages(run, MARKER).last or raise Runs::Failure.new("error", "The play reported nothing.")
      report = JSON.parse(message.delete_prefix(MARKER))
      raise Runs::Failure.new("error", "The play's report isn't the shape backups.yml prints.") unless report.is_a?(Hash) && report["units"].is_a?(String)

      report
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape backups.yml prints.")
    end

    def units_of(report) = report["units"].split(/\n\s*\n/).map { |block| block.lines.to_h { _1.chomp.split("=", 2) } }.index_by { _1["Id"] }

    # A oneshot service is activating for as long as it runs.
    def running?(report, method) = units_of(report).values_at(*TIMERS.fetch(method).map { _1.sub(/\.timer\z/, ".service") }).any? { _1.to_h["ActiveState"] == "activating" }

    # Older than its interval allows, or from before the last run that should have ended by now, unless that one still runs.
    def overdue?(newest, inputs)
      allowed = ALLOWED_AGE.fetch(inputs["method"] == "pgbackrest" ? "pgbackrest" : inputs["interval"].to_s, ALLOWED_AGE["daily"])
      allowed += 1.hour if inputs["zone"]
      newest < Time.current - allowed || (!@running && @deadline.due.present? && newest < @deadline.due)
    end

    # systemctl show's blocks: each timer the method runs must be active, and each service's last run must have succeeded.
    def unit_problems(report, method)
      units = units_of(report)
      problems = TIMERS.fetch(method).reject { units.dig(_1, "ActiveState") == "active" }.map { "#{_1} isn't running: no backups are being taken." }
      problems + TIMERS.fetch(method).filter_map do |timer|
        service = timer.sub(/\.timer\z/, ".service")
        result = units.dig(service, "Result")
        "The last #{service} run failed (#{result})." if result && result != "success"
      end
    end

    def pg_dump_state(reader, inputs)
      dumps = latest_dumps(reader, inputs["databases"])
      problems = dumps.filter_map do |db, dump|
        "#{db}'s newest dump is from #{dump.updated_at.utc.to_fs(:db)} UTC: overdue for a #{inputs['interval']} backup." if dump && overdue?(dump.updated_at, inputs)
      end
      problems += dumps.select { |_, dump| dump.nil? }.keys.map { "#{_1} has no dump in the bucket yet." } if dumps.values.any?
      details = dumps.transform_values { _1 && { "name" => _1.name, "bytes" => _1.bytes, "at" => _1.updated_at.utc.iso8601 } }
      { problems:, details:, last: dumps.values.compact.map(&:updated_at).min }
    end

    # pgBackRest's stanza codes: 0 ok, 2 no valid backup yet (a fresh policy waits), anything else a problem.
    NO_BACKUP_YET = 2
    # WAL may sit unarchived this long with segments waiting before it is a problem; an idle server makes none.
    ARCHIVE_LAG = 1.hour

    def pgbackrest_state(report, inputs)
      problems = []
      errors = report["errors"].is_a?(Hash) ? report["errors"] : {}
      problems << "pgBackRest couldn't read its repository: #{errors['info']}" if errors["info"].present?
      problems << "WAL archiving's state couldn't be read: #{errors['archiver']}" if errors["archiver"].present?
      backups = Array(report["backups"]).select { _1.is_a?(Array) && _1.size == 4 }
      status = report["stanza_status"]
      if status && status != 0 && !(status == NO_BACKUP_YET && backups.empty?)
        problems << "pgBackRest reports its stanza with code #{status}: run pgbackrest info on the instance."
      end
      newest = backups.max_by { _1[0].to_i }
      last = newest && Time.zone.at(newest[0].to_i)
      problems << "The newest pgBackRest backup, from #{last.utc.to_fs(:db)} UTC, ended in an error." if newest && newest[3]
      problems << "The newest pgBackRest backup is from #{last.utc.to_fs(:db)} UTC: overdue." if last && overdue?(last, inputs)
      mode, archived, failed, _count, now, archived_wal, current_wal = Array(report["archiver"])
      problems << "WAL archiving is #{mode.inspect}, not on: no point-in-time restore past the last backup." if mode && mode != "on"
      problems << "WAL archiving has failed since #{Time.zone.at(failed.to_i).utc.to_fs(:db)} UTC." if failed.to_i.positive? && failed.to_i > archived.to_i
      if behind?(archived_wal, current_wal) && now.to_i - archived.to_i > ARCHIVE_LAG
        problems << "WAL archiving is behind: the last segment archived was #{archived_wal}, #{((now.to_i - archived.to_i) / 3600.0).round(1)} hours ago, and #{current_wal} is current."
      end
      details = { "backups" => timed(report).last(5).map { |(stop, type, bytes, error), start| backup_detail(stop, type, bytes, error, start) },
                  "oldest_ended" => report["oldest_stop"] && Time.zone.at(report["oldest_stop"].to_i).utc.iso8601,
                  "last_archived_at" => (Time.zone.at(archived.to_i).utc.iso8601 if archived.to_i.positive?), "archive_max" => report["archive_max"] }
      { problems:, details:, last: }
    end

    # Each well-formed backup with when it began, from the play's starts, which run alongside its backups.
    def timed(report)
      starts = Array(report["starts"])
      Array(report["backups"]).each_with_index.filter_map { |backup, i| [ backup, starts[i] ] if backup.is_a?(Array) && backup.size == 4 }
    end

    # One pgBackRest backup: when it stopped, its type and size, and how long it took when the play said when it began.
    def backup_detail(stop, type, bytes, error, start)
      took = stop.to_i - start.to_i if start.is_a?(Integer) && start.positive? && stop.to_i >= start
      { "at" => Time.zone.at(stop.to_i).utc.iso8601, "type" => type, "bytes" => bytes, "error" => error }.merge(took ? { "seconds" => took } : {})
    end

    # Whether segments are waiting: the current WAL file is more than one past the last archived (the current one is
    # still being written). Names are timeline, log and segment in hex; a log holds 256 segments of 16 MB.
    def behind?(archived, current)
      return false unless archived.to_s.match?(/\A\h{24}\z/) && current.to_s.match?(/\A\h{24}\z/)

      position = ->(name) { (name[8, 8].to_i(16) * 256) + name[16, 8].to_i(16) }
      position.(current) - position.(archived) > 1
    end

    def summarize(state, method, last, problems)
      head = { "ok" => "Backups are current", "waiting" => "No backup yet", "problem" => "#{problems.size} #{problems.one? ? 'problem' : 'problems'}" }.fetch(state)
      "#{head} (#{method}#{", newest #{last.utc.to_fs(:db)} UTC" if last}).#{" #{problems.join(' ')}" if problems.any?}"
    end

    def record!(run, state, method, **values)
      Instance.record_check(BackupCheck, tenant: run.root, name: run.parameters.fetch("instance"), kind: "status", run:, state:, backup_method: method,
                            checked_at: Time.current, **values)
    end
  end
end
