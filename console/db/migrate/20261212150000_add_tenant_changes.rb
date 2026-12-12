# The tenant change kind (ACCESS-SEGMENTS, ADR 0021 section 5, "How it runs"): a change of the generated tenants file,
# planned and applied in the host root and the network project, and the worker's assignment of a tenant's interface in
# OPNsense, a run of its own. A tenant keeps its second change (the file with its interface set) and a note on why its
# assignment waits for the owner.
class AddTenantChanges < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "tenant" ].freeze
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "tenant_assign" ].freeze

  def up
    kinds(KINDS_AFTER)
    jobs(JOBS_AFTER)
    add_reference :tenants, :assign_change_request, foreign_key: { to_table: :change_requests, on_delete: :nullify }
    add_column :tenants, :note, :text
  end

  def down
    remove_column :tenants, :note
    remove_reference :tenants, :assign_change_request, foreign_key: { to_table: :change_requests }
    execute("DELETE FROM runs WHERE job_type = 'tenant_assign'")
    jobs(JOBS_BEFORE)
    execute("UPDATE tenants SET change_request_id = NULL WHERE change_request_id IN (SELECT id FROM change_requests WHERE kind = 'tenant')")
    execute("DELETE FROM change_requests WHERE kind = 'tenant'")
    kinds(KINDS_BEFORE)
  end

  private

  def kinds(kinds)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{kinds.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
