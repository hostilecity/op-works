# A rebuild (VOLUME-REBUILD; owner, 2026-12-21): rebuild_data_lost, the services whose data on the system disk the
# operator confirmed losing, by typing the instance's name, checked again at approval; host_key_retrust_at, set by the
# apply that replaced the instance's VM, until the change's own run has trusted the new VM's SSH host key.
class AddRebuildConfirmationAndHostKey < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :rebuild_data_lost, :jsonb
    add_column :change_requests, :host_key_retrust_at, :datetime
  end
end
