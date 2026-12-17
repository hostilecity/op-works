# FLEET-AGENT-SERVICE (FR-1.3, FR-4.1; ADR 0015 as amended): the fleet agent is a service the worker's Ansible run
# installs, at request or later, and Remove uninstalls it and retires its host.
#
# - instances.fleet_host_id: the fleet-cmdb host the console pre-registered for the VM, set by the services apply before
#   the token is redeemed, used by VM retire and Remove, and cleared once Remove's retire succeeds. Copied here from each
#   instance's creating request (change_requests.fleet_host_id, which now stays only for history), as
#   ChangeRequest.creating_request finds it: the newest merged request for its file, when the instance is in git and the
#   newest merged change for that file isn't a retire. Plain SQL: the models change with this migration.
# - instances.fleet_liveness and fleet_read_at: whether fleet-cmdb has the host online, as the worker last read it.
# - instances.fleet_agent goes: whether a VM has the agent is whether its services file lists fleet_agent.
# - The request's sealed token goes (token_box, token_saved_at, token_expires_at): no token is ever stored now.
# - A request still pre-registering (proposing, fleet_state registering) can't go on: its fleet_preregister job is gone.
#   It fails, saying to request the VM again with the agent as a service; its run, queued or running, ends too.
class AddFleetAgentService < ActiveRecord::Migration[8.1]
  STOPPED = "FLEET-AGENT-SERVICE stopped this request while it pre-registered its host: the fleet agent is a service now. " \
            "Request the VM again, picking the fleet agent in its Services step".freeze

  def up
    execute(<<~SQL.squish)
      UPDATE change_requests SET state = 'failed', fleet_state = 'register_failed', fleet_note = #{connection.quote(STOPPED)},
             failure = #{connection.quote(STOPPED)}, updated_at = now()
      WHERE state = 'proposing' AND fleet_state = 'registering'
    SQL
    execute(<<~SQL.squish)
      UPDATE runs SET state = 'failed', failure_reason = 'refused', finished_at = now(), updated_at = now()
      WHERE job_type = 'fleet_preregister' AND state IN ('queued', 'running')
    SQL
    add_column :instances, :fleet_host_id, :bigint
    add_column :instances, :fleet_liveness, :string, limit: 16
    add_column :instances, :fleet_read_at, :datetime

    execute(<<~SQL.squish)
      UPDATE instances SET fleet_host_id = (
        SELECT c.fleet_host_id FROM change_requests c WHERE c.target_path = tenants.root || '/instance_' || instances.name || '.tf'
          AND c.merged_at IS NOT NULL AND c.kind = 'request' ORDER BY c.merged_at DESC, c.id DESC LIMIT 1)
      FROM tenants
      WHERE tenants.key = instances.tenant AND instances.in_git AND instances.address = 'module.' || instances.name
        AND (SELECT kind FROM change_requests c WHERE c.target_path = tenants.root || '/instance_' || instances.name || '.tf' AND c.merged_at IS NOT NULL
             ORDER BY c.merged_at DESC, c.id DESC LIMIT 1) <> 'retire'
    SQL

    remove_column :instances, :fleet_agent
    remove_check_constraint :change_requests, name: "change_requests_token_has_time"
    remove_column :change_requests, :token_box
    remove_column :change_requests, :token_saved_at
    remove_column :change_requests, :token_expires_at
  end

  # The tokens aren't restored: they were spent or expired, and none is issued now.
  def down
    add_column :change_requests, :token_expires_at, :datetime
    add_column :change_requests, :token_saved_at, :datetime
    add_column :change_requests, :token_box, :binary
    add_check_constraint :change_requests, "token_box IS NULL OR token_saved_at IS NOT NULL", name: "change_requests_token_has_time"
    add_column :instances, :fleet_agent, :boolean
    remove_column :instances, :fleet_read_at
    remove_column :instances, :fleet_liveness
    remove_column :instances, :fleet_host_id
  end
end
