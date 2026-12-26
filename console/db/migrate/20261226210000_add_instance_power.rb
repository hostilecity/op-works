# Stopping and starting an instance (INSTANCE-POWER): the job type power (ADR 0003), how one ends when it doesn't end as
# asked (Run::FAILURE_REASONS), what its run saw (runs.power), and, on the instance, that it was stopped from the console
# (stopped_at, stopped_by_label), when a run last saw its power live (power_seen_at), which an older plan doesn't undo, and the
# change whose apply found it off, until the run that stops it again has started (stop_owed_for).
class AddInstancePower < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose
                   alias_sync size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install postgres_read
                   postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance docker_read
                   docker_prune container_logs system_disk old_copy].freeze
  REASONS_BEFORE = %w[interrupted not_queued exit_status error locked check_failed needs_approval refused rejected not_rebooted still_running no_sign_in not_known not_back lost
                      not_switched switch_not_known tunnel_down].freeze
  REASONS = %w[not_stopped still_on not_started not_up power_not_known].freeze

  def up
    add_column :runs, :power, :jsonb
    add_column :instances, :stopped_at, :datetime
    add_column :instances, :stopped_by_label, :string
    add_column :instances, :power_seen_at, :datetime
    add_column :instances, :stop_owed_for, :bigint
    lists([ *JOBS_BEFORE, "power" ], [ *REASONS_BEFORE, *REASONS ])
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'power'")
    lists(JOBS_BEFORE, REASONS_BEFORE)
    remove_column :instances, :stop_owed_for
    remove_column :instances, :power_seen_at
    remove_column :instances, :stopped_by_label
    remove_column :instances, :stopped_at
    remove_column :runs, :power
  end

  private

  def lists(jobs, reasons)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
    remove_check_constraint :runs, name: "runs_failure_reason_known"
    add_check_constraint :runs, "failure_reason IS NULL OR failure_reason IN (#{reasons.map { "'#{_1}'" }.join(', ')})", name: "runs_failure_reason_known"
  end
end
