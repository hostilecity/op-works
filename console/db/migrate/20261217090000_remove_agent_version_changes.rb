# The fleet agent version is chosen when the agent is installed, the latest fleet-cmdb serves by default, and fleet-cmdb
# upgrades and rolls back enrolled agents (owner, 2026-12-17): Settings, Fleet agent and the version file it changed
# (tf-config/generated/fleet_agent.tfvars, ADR 0013) are gone. Their agent_version changes stay, read-only, for their
# history (ChangeRequest::LEGACY_KINDS), so the kind stays allowed and nothing is deleted; runs.agent_version stays too,
# no longer written. Nothing can take an open one forward after this deploy, so the migration refuses to run while one
# is proposing, waiting for approval or applying: reject it, or let its apply finish, then deploy again.
class RemoveAgentVersionChanges < ActiveRecord::Migration[8.1]
  OPEN = %w[proposing waiting_for_approval applying].freeze

  def up
    open = select_values("SELECT id FROM change_requests WHERE kind = 'agent_version' AND state IN (#{OPEN.map { quote(_1) }.join(', ')}) ORDER BY id")
    return if open.empty?

    raise ActiveRecord::MigrationError, "Fleet agent version #{open.one? ? 'change' : 'changes'} #{open.map { "##{_1}" }.to_sentence} " \
                                        "#{open.one? ? 'is' : 'are'} still open: reject #{open.one? ? 'it' : 'them'} on #{open.one? ? 'its' : 'their'} page, or let the apply finish, then deploy again. " \
                                        "Settings, Fleet agent is gone, so nothing could finish #{open.one? ? 'it' : 'them'} after this deploy."
  end

  def down; end
end
