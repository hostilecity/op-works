module Runs
  # Back up now (SERVICE-TABS-POSTGRES, FR-5.1): one backup of an instance outside its schedule, from the PostgreSQL
  # tab, with no confirmation since it only adds a backup. ansible/backup_now.yml starts the method's unit once
  # (op-works-backup.service for pg_dump, op-works-backup-diff.service for pgBackRest's differential) and waits for it to
  # end; it refuses while any backup unit runs. The unit reports no progress, so neither does the run. When the unit ends
  # the run starts the usual backup check, and the tab's last backup, size and duration come from that.
  #
  # Back up and rebuild (VOLUME-REBUILD; owner, 2026-12-21) starts it with rebuild: from that click it holds the instance
  # (RebuildRequest.backing_up), and once the backup succeeds it opens the rebuild's change itself, with every refusal
  # checked again. When the backup fails, or a refusal applies now, nothing is opened and the run says why.
  class BackupNowJob < RunJob
    include BackupWork

    job_type "backup_now"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :rebuild, :choice, in: [ RebuildRequest::GATE ], optional: true
    # The instance's name, typed in the Rebuild dialog to confirm losing the data on its system disk.
    parameter :confirm_name, :name, optional: true
    # The services the card listed as on the system disk, as one digest (RebuildRequest.confirmed_digest): the change
    # opens only if the list is the same then (review of #359).
    parameter :confirmed_data, :identifier, optional: true
    # A move of PostgreSQL's data (MOUNT-MOVE): the volume it goes to, or the system disk. Its change opens once the backup
    # succeeded, as a rebuild's, but nothing is held meanwhile: every refusal is asked again then.
    parameter :move_to, :name, optional: true
    # Its own key, not the Ansible one: a backup may take hours, and reads, checks and maintenance go on beside it as
    # they do beside the timer's.
    limits_concurrency to: 1, key: ->(run_id) { "backup_now:#{Run.find(run_id).parameters['instance']}" }, duration: 7.hours
    ANSIBLE_TIMEOUT = (6.hours + 15.minutes)
    BUSY = "OP_WORKS_BACKUP_NOW_BUSY ".freeze
    DONE = "OP_WORKS_BACKUP_NOW ".freeze
    UNITS = { "pg_dump" => "op-works-backup.service", "pgbackrest" => "op-works-backup-diff.service" }.freeze

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      DataMoveHold.refusal(tenant, name)&.then { raise Runs::Failure.new("refused", _1) } unless run.parameters["move_to"]
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        method = backup_inputs!["method"]
        recap = playbook(log, workspace, host, {}, check: false, file: "backup_now.yml")
        refuse_busy!(run)
        raise Runs::Failure.new("check_failed", "The backup didn't start#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}: the log says why.") unless recap&.finished?

        ended = reported(run)
        Runs.check_backups!(tenant:, name:, actor: Audit::SYSTEM)
        took = ended["ended"].to_i - ended["started"].to_i
        what = method == "pgbackrest" ? "A pgBackRest differential" : "A pg_dump of each database"
        raise Runs::Failure.new("exit_status", "#{what} failed (#{UNITS.fetch(method)}: #{ended['result'].presence || 'no result'}). A backup check was started.") unless ended["result"] == "success"

        summary = "#{what} finished in #{ActiveSupport::Duration.build(took.clamp(0, 10.days.to_i)).inspect}. A backup check was started: the tab shows its size from there."
        run.update_columns(summary:)
        log.console(summary)
      end
      open_rebuild(run, log) if run.parameters["rebuild"]
      open_move(run, log) if run.parameters["move_to"]
    end

    private

    # The rebuild's change, opened by the worker for whoever clicked, once the backup succeeded, and only while they may
    # still sign in (on the allowlist): refused, nothing is opened, and the run fails saying the backup succeeded and why
    # the rebuild wasn't opened.
    def open_rebuild(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      starter = allowed_starter(run, RebuildRequest::NOT_OPENED)

      instance = Instance.current.find_by(tenant:, name:)
      request = instance && RebuildRequest.new(instance:, confirm_name: run.parameters["confirm_name"], confirmed_digest: run.parameters["confirmed_data"], gate: run)
      change = request&.submit!(actor: starter)
      unless change
        reason = request ? request.errors[:base].first : "#{name} isn't an instance in #{Tenants::Roots.label(tenant)} now."
        raise Runs::Failure.new("refused", "#{RebuildRequest::NOT_OPENED}: #{reason}")
      end

      run.update_columns(summary: "#{run.summary} Opened the rebuild, change ##{change.id}.")
      log.console("Opened the rebuild of #{name}, change ##{change.id}: approve its plan to rebuild.")
    end

    def allowed_starter(run, not_opened)
      return run.starter if run.starter.is_a?(Operator) && run.starter.allowlisted?

      raise Runs::Failure.new("refused", "#{not_opened}: whoever started it is no longer on the allowlist.")
    end

    def open_move(run, log)
      tenant, name, to = run.parameters.values_at("tenant", "instance", "move_to")
      starter = allowed_starter(run, MountMoveRequest::NOT_OPENED)
      instance = Instance.current.find_by(tenant:, name:)
      raise Runs::Failure.new("refused", "#{MountMoveRequest::NOT_OPENED}: #{name} isn't an instance in #{Tenants::Roots.label(tenant)} now.") unless instance

      request = MountMoveRequest.new(instance:, to: (to unless to == MountMoveRequest::SYSTEM_DISK), backup_run: run)
      change = request.submit!(actor: starter) or raise Runs::Failure.new("refused", "#{MountMoveRequest::NOT_OPENED}: #{request.errors[:base].first}")
      run.update_columns(summary: "#{run.summary} Opened the move, change ##{change.id}.")
      log.console("Opened change ##{change.id}: approve it to move the data.")
    end

    # Another backup was running: which, and since when, from the play's line.
    def refuse_busy!(run)
      message = play_messages(run, BUSY).last or return
      unit, since = JSON.parse(message.delete_prefix(BUSY))
      started = since.to_i.positive? ? " started #{Time.zone.at(since.to_i).utc.strftime('%-d %b %H:%M')} UTC" : ""
      raise Runs::Failure.new("refused", "A backup is already running (#{unit}#{started}). Wait for it to end, then back up again if you still need to.")
    rescue JSON::ParserError, TypeError
      raise Runs::Failure.new("refused", "A backup is already running. Wait for it to end, then back up again if you still need to.")
    end

    def reported(run)
      message = play_messages(run, DONE).last or raise Runs::Failure.new("error", "The play reported nothing.")
      report = JSON.parse(message.delete_prefix(DONE))
      report.is_a?(Hash) ? report : raise(Runs::Failure.new("error", "The play's report isn't the shape backup_now.yml prints."))
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape backup_now.yml prints.")
    end
  end
end
