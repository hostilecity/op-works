# The owner's VPN as a source of inbound rules (VPN-NETWORK, ADR 0024 as amended 2026-12-30): every device on it, from its own interface in
# OPNsense. In a tenant's access file it is a rule from the network KEY. It is no network of an instance's, so it isn't one of
# Generated::InstanceFile.networks, and has no subnet that the console knows.
#
# The owner names its interface in tf-config/projects/network/networks.auto.tfvars (network_interfaces.vpn); it is offered once a plan of
# main has read that (NetworkSetting).
module VpnNetwork
  KEY = "vpn".freeze
  LABEL = "VPN".freeze
  DETAIL = "every device on it".freeze
  # An assigned interface's identifier. Not a group's, such as wireguard: OPNsense's docs advise against its net.
  INTERFACE = /\Aopt[0-9]+\z/

  def self.offered? = NetworkSetting.latest&.vpn_interface.present?

  # Whether a rule of an access file is from it.
  def self.source?(rule) = rule.values_at("from", "source") == [ "network", KEY ]
end
