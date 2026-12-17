# A requested VM's first install of its services (SERVICES-MARKETPLACE): the service_install run, after the apply that
# created it.
class AddServiceInstallRuns < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "service_install" ].freeze

  def up = jobs(JOBS_AFTER)

  def down
    execute("DELETE FROM runs WHERE job_type = 'service_install'")
    jobs(JOBS_BEFORE)
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
