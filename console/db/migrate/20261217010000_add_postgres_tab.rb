# The PostgreSQL tab (SERVICE-TABS-POSTGRES): the latest postgres_read run's result, one row per instance, and the new
# job types: postgres_read, postgres_maintenance (VACUUM ANALYZE, reindex, end session), postgres_upgrade (an Ansible
# apply outside a change) and backup_now.
class AddPostgresTab < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "postgres_read", "postgres_maintenance", "postgres_upgrade", "backup_now" ].freeze

  def up
    create_table :postgres_reads do |t|
      t.string :tenant, limit: 63, null: false
      t.string :name, limit: 63, null: false
      t.references :run, foreign_key: { on_delete: :nullify }, index: true
      t.datetime :read_at, null: false
      t.jsonb :data, null: false, default: {}
      t.timestamps
      t.index %i[tenant name], unique: true
      t.check_constraint "jsonb_typeof(data) = 'object'", name: "postgres_reads_data_is_object"
    end
    jobs(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type IN ('postgres_read', 'postgres_maintenance', 'postgres_upgrade', 'backup_now')")
    jobs(JOBS_BEFORE)
    drop_table :postgres_reads
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
