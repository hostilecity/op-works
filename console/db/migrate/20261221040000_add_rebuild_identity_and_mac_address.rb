# A rebuild (VOLUME-REBUILD; review of #359, owner 2026-12-21): rebuild_identity, what the apply recorded of the VM it
# replaces (its id, MAC address and disks), from which a partial apply is finished; and each instance's MAC address as
# its plan saw it in state, which a rebuild pins so its DHCP reservation and address survive.
class AddRebuildIdentityAndMacAddress < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :rebuild_identity, :jsonb
    add_column :instances, :mac_address, :string, limit: 17
  end
end
