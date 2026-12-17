# The Tunnel tab (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8): what the latest tunnel_read found on one instance with Cloudflare
# Tunnel, one row per instance, replaced by each read, and each route's DNS record as the root's last plan found it. One
# job type, tunnel_read (ADR 0003's amendment, approved by the owner, 2026-12-17).
class AddTunnelReads < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install
                   postgres_read postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "tunnel_read" ].freeze

  def up
    create_table :tunnel_reads do |t|
      t.string :tenant, limit: 63, null: false
      t.string :name, limit: 63, null: false
      # The latest read of the instance: nil until one ran.
      t.references :run, foreign_key: { on_delete: :nullify }
      t.string :state, limit: 16
      t.datetime :read_at
      # What the instance said (tunnel_read.yml's report, parsed and redacted), from the latest read that reached it.
      t.jsonb :vm, null: false, default: {}
      # The request counters of the last reads, [[time, requests, errors]], for the last hour's figures.
      t.jsonb :samples, null: false, default: []
      # Each route's DNS record as the tenant root's last plan found it: { hostname => in_place, pending or drifted }.
      t.jsonb :dns, null: false, default: {}
      t.references :dns_run, foreign_key: { to_table: :runs, on_delete: :nullify }
      t.datetime :dns_read_at
      t.timestamps
      t.index %i[tenant name], unique: true
      t.check_constraint "state IS NULL OR state IN ('online', 'degraded', 'offline', 'unreachable', 'failed')", name: "tunnel_reads_state_known"
      t.check_constraint "jsonb_typeof(vm) = 'object' AND jsonb_typeof(samples) = 'array' AND jsonb_typeof(dns) = 'object'", name: "tunnel_reads_json_shapes"
    end
    jobs(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'tunnel_read'")
    jobs(JOBS_BEFORE)
    drop_table :tunnel_reads
  end

  private

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
