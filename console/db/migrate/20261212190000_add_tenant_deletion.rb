# Deleting a tenant (ACCESS-SEGMENTS part 5, ADR 0021 section 5): the tenant keeps the change its deletion is on and
# when its interface was unassigned, the
# worker unassigns its interface in a run of its own (tenant_unassign) and closes released changes' pull requests
# (pull_close), and a tenant change merged but stuck (failed after its merge) can be superseded by a deletion, so it no
# longer holds the tenants file.
class AddTenantDeletion < ActiveRecord::Migration[8.1]
  STATES_BEFORE = %w[proposing waiting_for_approval applying applied rejected failed].freeze
  STATES_AFTER = [ *STATES_BEFORE, "superseded" ].freeze
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "tenant_unassign", "pull_close" ].freeze

  def up
    states(STATES_AFTER)
    jobs(JOBS_AFTER)
    add_reference :tenants, :delete_change_request, foreign_key: { to_table: :change_requests, on_delete: :nullify }
    add_column :tenants, :unassigned_at, :datetime
  end

  def down
    remove_column :tenants, :unassigned_at
    remove_reference :tenants, :delete_change_request, foreign_key: { to_table: :change_requests }
    execute("DELETE FROM runs WHERE job_type IN ('tenant_unassign', 'pull_close')")
    jobs(JOBS_BEFORE)
    execute("UPDATE change_requests SET state = 'failed' WHERE state = 'superseded'")
    states(STATES_BEFORE)
  end

  private

  def states(states)
    remove_check_constraint :change_requests, name: "change_requests_state"
    add_check_constraint :change_requests, "state IN (#{states.map { "'#{_1}'" }.join(', ')})", name: "change_requests_state"
  end

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
