# Restores into a new database beside the original (P5-RUNS, FR-5.4): the restore job type.
class AllowRestores < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync size_check backup_check].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "restore" ].freeze

  def up = replace(JOBS_AFTER)

  def down
    execute("DELETE FROM runs WHERE job_type = 'restore'")
    replace(JOBS_BEFORE)
  end

  private

  def replace(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
