# Every day (config/recurring.yml): a backup check of each current instance with a backup policy on main (P5-RUNS,
# AC-5.3), so a stopped timer, an overdue backup or WAL archiving that stopped shows within a day. RestoreTestsJob runs
# a restore test of each instead (weekly). Skipped while VM access or the Backup bucket isn't set up.
class BackupChecksJob < ApplicationJob
  queue_as :default

  def perform(restore_tests: false)
    return unless Integration.for("vm_access").set_up? && Integration.for("backup_bucket").set_up?

    current = Instance.current.pluck(:project, :name).to_set
    InstanceService.where(state: "generated").where("services ? 'backup_agent'").find_each do |row|
      next unless current.include?([ row.project, row.name ])

      restore_tests ? Runs.test_restore!(project: row.project, name: row.name, actor: Audit::SYSTEM) : Runs.check_backups!(project: row.project, name: row.name, actor: Audit::SYSTEM)
    end
  end
end
