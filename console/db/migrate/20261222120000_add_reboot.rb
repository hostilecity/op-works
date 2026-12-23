# Rebooting an instance (INSTANCE-REBOOT): the job type reboot (ADR 0003), how one ends when it doesn't end with "back"
# (Run::FAILURE_REASONS), what a reboot's run saw (runs.reboot: when the restart was asked, the boot id before, how it
# ended), and the roots an apply has had its turn on (runs.turn_roots, Runs::RootTurn).
class AddReboot < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install
                   postgres_read postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "reboot" ].freeze
  REASONS_BEFORE = %w[interrupted not_queued exit_status error locked check_failed needs_approval refused rejected].freeze
  REASONS_AFTER = [ *REASONS_BEFORE, "not_rebooted", "still_running", "no_sign_in", "not_known", "not_back", "lost" ].freeze

  def up
    add_column :runs, :reboot, :jsonb
    add_column :runs, :turn_roots, :string, array: true
    lists(JOBS_AFTER, REASONS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'reboot'")
    lists(JOBS_BEFORE, REASONS_BEFORE)
    remove_column :runs, :turn_roots
    remove_column :runs, :reboot
  end

  private

  def lists(jobs, reasons)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
    remove_check_constraint :runs, name: "runs_failure_reason_known"
    add_check_constraint :runs, "failure_reason IS NULL OR failure_reason IN (#{reasons.map { "'#{_1}'" }.join(', ')})", name: "runs_failure_reason_known"
  end
end
