# Each tenant's port group, named t_<project> as its OPNsense interface, on its posture's vSwitch, tagging its VLAN.
# Nothing on it may sniff the vSwitch, change its MAC or forge a source (ADR 0021 section 5). Port groups made by hand
# (Public, Protected and Private Network) are never in this state.
resource "vsphere_host_port_group" "tenant" {
  for_each = var.tenants

  name                = each.value.name
  host_system_id      = data.vsphere_host.host.id
  virtual_switch_name = each.value.vswitch
  vlan_id             = each.value.vlan

  allow_promiscuous      = false
  allow_mac_changes      = false
  allow_forged_transmits = false
}

output "port_groups" {
  description = "Each tenant's port group and VLAN."
  value       = { for project, pg in vsphere_host_port_group.tenant : project => { name = pg.name, vlan = pg.vlan_id } }
}
