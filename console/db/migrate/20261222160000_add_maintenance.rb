# Maintenance mode (INSTANCE-MAINTENANCE): the console's copy of who is in maintenance (maintenances), what a switch's run
# found (runs.maintenance), its job type (ADR 0003) and how one ends when it doesn't switch (Run::FAILURE_REASONS).
class AddMaintenance < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install
                   postgres_read postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "maintenance" ].freeze
  REASONS_BEFORE = %w[interrupted not_queued exit_status error locked check_failed needs_approval refused rejected
                      not_rebooted still_running no_sign_in not_known not_back lost].freeze
  REASONS_AFTER = [ *REASONS_BEFORE, "not_switched", "switch_not_known", "tunnel_down" ].freeze

  def up
    create_table :maintenances do |t|
      t.references :instance, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.boolean :on, null: false, default: false
      # The tunnels it is on, each by its instance's id.
      t.bigint :tunnels, array: true, null: false, default: []
      t.string :changed_by_label, limit: 254
      t.datetime :changed_at
      t.timestamps
    end
    add_check_constraint :maintenances, "\"on\" OR tunnels = '{}'", name: "maintenances_off_on_no_tunnel"
    add_column :runs, :maintenance, :jsonb
    lists(JOBS_AFTER, REASONS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'maintenance'")
    lists(JOBS_BEFORE, REASONS_BEFORE)
    remove_column :runs, :maintenance
    drop_table :maintenances
  end

  private

  def lists(jobs, reasons)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
    remove_check_constraint :runs, name: "runs_failure_reason_known"
    add_check_constraint :runs, "failure_reason IS NULL OR failure_reason IN (#{reasons.map { "'#{_1}'" }.join(', ')})", name: "runs_failure_reason_known"
  end
end
