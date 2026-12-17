# MOVE-RESTARTS-SERVICES (FR-6.7, FR-4.2): one job type, services_restart, which restarts a VM's Docker daemon and its
# long-lived containers and checks their resolvers: after a move of a VM with docker, and from its Services tab. ADR 0003
# amendment, for the owner.
class AddServicesRestart < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install
                   postgres_read postgres_maintenance postgres_upgrade backup_now runner_read runner_restart].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "services_restart" ].freeze

  def up = jobs(JOBS_AFTER)

  def down
    execute("DELETE FROM runs WHERE job_type = 'services_restart'")
    jobs(JOBS_BEFORE)
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
