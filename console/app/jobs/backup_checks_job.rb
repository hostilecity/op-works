# Every hour (config/recurring.yml): starts a backup check of each current instance with a backup policy on main (P5-RUNS,
# AC-5.3) that is due one: daily at 06:10 UTC, and after each run its schedule had (BackupDeadline), so a missed night, a
# stopped timer or WAL archiving that stopped shows within a day. RestoreTestsJob runs a restore test of each instead
# (weekly). Skipped while VM access or the Backup bucket isn't set up.
class BackupChecksJob < ApplicationJob
  queue_as :default

  def perform(restore_tests: false)
    return unless Integration.for("vm_access").set_up? && Integration.for("backup_bucket").set_up?

    current = Instance.current.pluck(:tenant, :name).to_set
    InstanceService.where(state: "generated").where("services ? 'backup_agent'").find_each do |row|
      next unless current.include?([ row.tenant, row.name ])

      if restore_tests then Runs.test_restore!(tenant: row.tenant, name: row.name, actor: Audit::SYSTEM)
      elsif check_due?(row) then Runs.check_backups!(tenant: row.tenant, name: row.name, actor: Audit::SYSTEM)
      end
    end
  end

  private

  # A policy never checked waits for the daily check: its instance may still be being set up.
  def check_due?(row, now: Time.current.utc)
    daily = now.change(hour: 6, min: 10)
    checked_at = BackupCheck.latest(row.tenant, row.name, "status")&.checked_at or return now >= daily && now < daily + 1.hour
    daily -= 1.day if daily > now
    checked_at < daily || BackupDeadline.new(tenant: row.tenant, name: row.name, inputs: row.services["backup_agent"].to_h, now:).unchecked?(checked_at)
  end
end
