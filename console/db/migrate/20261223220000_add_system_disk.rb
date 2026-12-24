# SYSTEM-DISK-GROW (FR-2.3; owner, 2026-12-23): what is behind each instance's root filesystem on its system disk
# (SystemDisk), the job type that grows it (ADR 0003), and whether a Grow says that it moves the instance's swap.
class AddSystemDisk < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose
                   alias_sync size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install postgres_read
                   postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance docker_read
                   docker_prune container_logs].freeze

  def up
    add_column :instances, :system_disk, :jsonb
    add_check_constraint :instances, "system_disk IS NULL OR jsonb_typeof(system_disk) = 'object'", name: "instances_system_disk_is_object"
    add_column :change_requests, :moves_swap, :boolean, null: false, default: false
    jobs([ *JOBS_BEFORE, "system_disk" ])
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'system_disk'")
    jobs(JOBS_BEFORE)
    remove_check_constraint :instances, name: "instances_system_disk_is_object"
    remove_column :instances, :system_disk
    remove_column :change_requests, :moves_swap
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
