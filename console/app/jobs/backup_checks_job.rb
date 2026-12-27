# Every hour (config/recurring.yml): starts a backup check of each current instance with a backup policy on main (P5-RUNS,
# AC-5.3) that is due one: daily at 06:10 UTC, and after each run its schedule had (BackupDeadline), so a missed night, a
# stopped timer or WAL archiving that stopped shows within a day. One that started less than two hours ago waits: the backup
# that was due while it was off may only now be on its way. RestoreTestsJob runs a restore test of each instead
# (weekly). Skipped while VM access or the Backup bucket isn't set up.
class BackupChecksJob < ApplicationJob
  queue_as :default

  def perform(restore_tests: false)
    return unless Integration.for("vm_access").set_up? && Integration.for("backup_bucket").set_up?

    current = Instance.checkable
    @started = InstanceStarts.names_since(BackupDeadline::MARGIN.ago)
    InstanceService.where(state: "generated").where("services ? 'backup_agent'").find_each do |row|
      next unless current.include?([ row.tenant, row.name ])

      if restore_tests then Runs.test_restore!(tenant: row.tenant, name: row.name, actor: Audit::SYSTEM)
      elsif check_due?(row) then Runs.check_backups!(tenant: row.tenant, name: row.name, actor: Audit::SYSTEM)
      end
    end
  end

  private

  # By the last try, also one that couldn't begin and so found nothing, or it would be tried again every hour. A start since
  # it may have made what it found wrong (BackupCheck#overtaken?), so it is looked at again.
  def check_due?(row, now: Time.current.utc)
    return false if @started.include?(row.name)

    daily = now.change(hour: 6, min: 10)
    daily -= 1.day if daily > now
    deadline = BackupDeadline.new(tenant: row.tenant, name: row.name, inputs: row.services["backup_agent"].to_h, now:)
    last = BackupCheck.latest(row.tenant, row.name, "status")
    tried_at = [ last_run_at(row), last&.checked_at ].compact.max or return deadline.first_check?(row.created_at, daily)
    tried_at < daily || deadline.unchecked?(tried_at) || (last&.only_overdue? && InstanceStarts.names_since(tried_at).include?(row.name))
  end

  def last_run_at(row) = Run.where(job_type: "backup_check", root: row.tenant).where("parameters->>'instance' = ?", row.name).maximum(:created_at)
end
