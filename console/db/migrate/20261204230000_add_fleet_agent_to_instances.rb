class AddFleetAgentToInstances < ActiveRecord::Migration[8.1]
  def change
    # Provisioned with the fleet agent, as its instance file declares (P1-AGENTS, FR-1.3). Null: git doesn't say (no
    # longer in git, or declared by an expression the plan can't read).
    add_column :instances, :fleet_agent, :boolean
  end
end
