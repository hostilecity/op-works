# The Docker tab (SERVICE-TABS-DOCKER, FR-4.2): what the latest docker_read found on one instance with Docker, one row per
# instance, replaced by each read. Three job types (ADR 0003): docker_read, docker_prune and container_logs, whose lines
# are kept in no table.
class AddDockerReads < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install
                   postgres_read postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance].freeze
  ADDED = %w[docker_read docker_prune container_logs].freeze

  def up
    create_table :docker_reads do |t|
      t.string :tenant, limit: 63, null: false
      t.string :name, limit: 63, null: false
      t.references :run, foreign_key: { on_delete: :nullify }
      t.string :state, limit: 16, null: false
      t.datetime :read_at, null: false
      # What the last read that got through found, and when.
      t.jsonb :found, null: false, default: {}
      t.datetime :found_at
      t.timestamps
      t.index %i[tenant name], unique: true
      t.check_constraint "state IN ('running', 'down', 'unreachable', 'failed')", name: "docker_reads_state_known"
      t.check_constraint "jsonb_typeof(found) = 'object'", name: "docker_reads_found_shape"
    end
    jobs([ *JOBS_BEFORE, *ADDED ])
  end

  def down
    execute("DELETE FROM runs WHERE job_type IN (#{ADDED.map { "'#{_1}'" }.join(', ')})")
    jobs(JOBS_BEFORE)
    drop_table :docker_reads
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
