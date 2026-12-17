# The fleet agent version is chosen when the agent is installed, the latest fleet-cmdb serves by default, and fleet-cmdb
# upgrades and rolls back enrolled agents (owner, 2026-12-17): Settings, Fleet agent and the version file it changed
# (tf-config/generated/fleet_agent.tfvars, ADR 0013) are gone. So are its agent_version changes, which wrote only that
# file (their proposals stay in the audit log, their pull requests on GitHub), and the plan runs' reading of the file.
class RemoveAgentVersionChanges < ActiveRecord::Migration[8.1]
  KINDS = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list].freeze

  def up
    execute("DELETE FROM change_requests WHERE kind = 'agent_version'")
    kinds(KINDS - [ "agent_version" ])
    remove_column :runs, :agent_version
  end

  def down
    add_column :runs, :agent_version, :string, limit: 14
    kinds(KINDS)
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
