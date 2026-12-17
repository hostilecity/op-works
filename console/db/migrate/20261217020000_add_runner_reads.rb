# A GitHub runner tab (SERVICE-TABS-RUNNER, FR-4.2): what the latest runner_read found on one VM, one row per VM,
# replaced by each read, and two job types: runner_read (the VM's runner and its jobs on GitHub, read-only) and
# runner_restart (restarts the runner's service once its current job has ended). ADR 0003 amendment, for the owner.
class AddRunnerReads < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install
                   postgres_read postgres_maintenance postgres_upgrade backup_now].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "runner_read", "runner_restart" ].freeze

  def up
    create_table :runner_reads do |t|
      t.string :tenant, limit: 63, null: false
      t.string :name, limit: 63, null: false
      t.references :run, foreign_key: { on_delete: :nullify }
      t.string :state, limit: 16, null: false
      t.datetime :read_at, null: false
      # What the VM said (runner_read.yml's report, parsed), from the latest read that reached it.
      t.jsonb :vm, null: false, default: {}
      # The runner's jobs on GitHub in the last week, newest first, and the workflow runs already read (id/attempt).
      t.jsonb :jobs, null: false, default: []
      t.jsonb :scanned_runs, null: false, default: []
      t.datetime :jobs_read_at
      t.string :jobs_note, limit: 300
      t.timestamps
      t.index %i[tenant name], unique: true
      t.check_constraint "state IN ('online', 'busy', 'offline', 'unreachable', 'failed')", name: "runner_reads_state_known"
      t.check_constraint "jsonb_typeof(jobs) = 'array' AND jsonb_typeof(scanned_runs) = 'array' AND jsonb_typeof(vm) = 'object'", name: "runner_reads_json_shapes"
    end
    jobs(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type IN ('runner_read', 'runner_restart')")
    jobs(JOBS_BEFORE)
    drop_table :runner_reads
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
