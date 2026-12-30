# OPNsense's interface of the owner's VPN, as the network project's settings name it (VPN-NETWORK): a source that rules can have once it is there.
class VpnInterface < ActiveRecord::Migration[8.1]
  def change = add_column(:network_settings, :vpn_interface, :string)
end
