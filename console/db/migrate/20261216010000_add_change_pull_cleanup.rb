# A change's pull request is never left open once the change can't go on (CHANGE-PR-CLEANUP): a change failed unmerged
# and replaced by a later change of its file is superseded by it (superseded_by), a propose whose plan was refused for
# something outside it keeps the head Plan again plans again (replan_head_sha), and the worker sweeps the console's open
# pull requests hourly (pull_reconcile).
class AddChangePullCleanup < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "pull_reconcile" ].freeze

  def up
    add_reference :change_requests, :superseded_by, foreign_key: { to_table: :change_requests, on_delete: :nullify }
    add_column :change_requests, :replan_head_sha, :string, limit: 40
    jobs(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'pull_reconcile'")
    jobs(JOBS_BEFORE)
    remove_column :change_requests, :replan_head_sha
    remove_reference :change_requests, :superseded_by, foreign_key: { to_table: :change_requests }
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
