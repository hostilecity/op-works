# A change may set the fleet agent version (FR-1.5, ADR 0013), and a plan run records the version it found on main.
class AllowAgentVersionChanges < ActiveRecord::Migration[8.1]
  def change
    remove_check_constraint :change_requests, "kind IN ('request', 'resize', 'retire')", name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN ('request', 'resize', 'retire', 'agent_version')", name: "change_requests_kind"
    add_column :runs, :agent_version, :string, limit: 14
  end
end
