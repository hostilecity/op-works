# The console talks to fleet-cmdb's operator API (ADR 0014, fleet-cmdb's ADR 0033): two job types, and what a change
# records about its fleet-cmdb host. A request pre-registers its host before its pull request opens; a retire, once
# applied, retires the host the console pre-registered. fleet_state is where that stands, fleet_note says why in words,
# fleet_host_id is fleet-cmdb's id for the host (a retire copies its request's, and retires only that host), fleet_run
# the latest run that worked on it, and token_expires_at the token's expiry as fleet-cmdb gave it.
class AddFleetCmdbToChangeRequests < ActiveRecord::Migration[8.1]
  TYPES = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose].freeze
  FLEET_TYPES = %w[fleet_preregister fleet_retire].freeze
  STATES = %w[registering registered register_failed retiring retired absent by_hand unchecked retire_failed].freeze

  def up
    job_types(TYPES + FLEET_TYPES)
    add_column :change_requests, :fleet_state, :string, limit: 16
    add_column :change_requests, :fleet_note, :text
    add_column :change_requests, :fleet_host_id, :bigint
    add_reference :change_requests, :fleet_run, foreign_key: { to_table: :runs }
    add_column :change_requests, :token_expires_at, :datetime
    add_check_constraint :change_requests, "fleet_state IS NULL OR fleet_state IN (#{STATES.map { connection.quote(_1) }.join(', ')})",
                         name: "change_requests_fleet_state_known"
  end

  def down
    remove_check_constraint :change_requests, name: "change_requests_fleet_state_known"
    remove_column :change_requests, :token_expires_at
    remove_reference :change_requests, :fleet_run, foreign_key: { to_table: :runs }
    remove_column :change_requests, :fleet_host_id
    remove_column :change_requests, :fleet_note
    remove_column :change_requests, :fleet_state
    execute "DELETE FROM runs WHERE job_type IN (#{FLEET_TYPES.map { connection.quote(_1) }.join(', ')})"
    job_types(TYPES)
  end

  private

  def job_types(types)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{types.map { connection.quote(_1) }.join(', ')})", name: "runs_job_type_listed"
  end
end
