# Database and disk sizes over time (P5-SIZES, FR-5.5): a daily size_check run reads each instance's databases'
# pg_database_size and its filesystems' usage over SSH, read-only, and keeps one row per subject per run.
class AddSizeSamples < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "size_check" ].freeze

  def up
    create_table :size_samples do |t|
      t.string :project, limit: 63, null: false
      t.string :name, limit: 63, null: false
      # database: a database's name. filesystem: a mount point.
      t.string :kind, limit: 16, null: false
      t.string :subject, limit: 255, null: false
      t.bigint :bytes, null: false
      # A filesystem's size, so its usage has a limit to fill.
      t.bigint :capacity
      t.datetime :taken_at, null: false
      t.references :run, foreign_key: { on_delete: :nullify }
      t.index %i[project name taken_at], name: "index_size_samples_on_instance_and_time"
      t.index :taken_at
      t.check_constraint "kind IN ('database', 'filesystem')", name: "size_samples_kind_known"
      t.check_constraint "bytes >= 0 AND (capacity IS NULL OR capacity >= 0)", name: "size_samples_sizes_positive"
    end
    replace(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'size_check'")
    replace(JOBS_BEFORE)
    drop_table :size_samples
  end

  private

  def replace(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
