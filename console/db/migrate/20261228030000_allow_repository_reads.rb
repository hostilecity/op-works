# Refresh in the runner's dialog (RUNNER-REGISTRATION-SCOPE): the job type repository_read (ADR 0003).
class AllowRepositoryReads < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose
                   alias_sync size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install postgres_read
                   postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance docker_read
                   docker_prune container_logs system_disk old_copy power].freeze

  def up = list([ *JOBS_BEFORE, "repository_read" ])

  def down
    execute("DELETE FROM runs WHERE job_type = 'repository_read'")
    list(JOBS_BEFORE)
  end

  private

  def list(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
