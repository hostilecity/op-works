# What the worker found of each instance's backups (P5-RUNS, FR-5.4): a backup_check run reads the host's timers,
# pgBackRest's view of its repository and WAL archiving, and the bucket's pg_dump objects; a restore_test run restores
# the latest backup into a scratch server and counts rows. One row per run.
class AddBackupChecks < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync size_check].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "backup_check" ].freeze

  def up
    create_table :backup_checks do |t|
      t.string :project, limit: 63, null: false
      t.string :name, limit: 63, null: false
      t.string :kind, limit: 16, null: false
      t.string :state, limit: 16, null: false
      t.string :backup_method, limit: 16
      t.text :summary
      t.jsonb :problems, null: false, default: []
      t.jsonb :details, null: false, default: {}
      t.datetime :last_backup_at
      t.datetime :checked_at, null: false
      t.references :run, foreign_key: { on_delete: :nullify }
      t.index %i[project name kind checked_at]
      t.check_constraint "kind IN ('status', 'restore_test')", name: "backup_checks_kind_known"
      t.check_constraint "state IN ('ok', 'waiting', 'problem', 'failed')", name: "backup_checks_state_known"
      t.check_constraint "jsonb_typeof(problems) = 'array'", name: "backup_checks_problems_is_array"
    end
    replace(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'backup_check'")
    replace(JOBS_BEFORE)
    drop_table :backup_checks
  end

  private

  def replace(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
