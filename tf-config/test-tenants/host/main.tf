# ACCESS-SEGMENTS-SPIKE (ADR 0021, OQ-15), step 3: two scratch tenant port groups on vSwitch0, the vSwitch whose uplink
# (vmnic0) reaches OPNsense's igb1, Protected Network's NIC, through the Cisco CBS250 (ESXi on GE8, OPNsense on GE10),
# where 2701-2799 are allowed tagged on both ports (owner, 2026-12-11). A throwaway root the
# owner runs by hand with local state (docs/runbooks/tenant-spike.md), as the op-works-net account, which holds only
# Host.Config.Network. Never from the console and never in the state bucket.

terraform {
  required_providers {
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "~> 2.12"
    }
  }
}

provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = var.allow_unverified_ssl
  api_timeout          = 10
}

data "vsphere_datacenter" "datacenter" {
  name = "dc-01"
}

data "vsphere_host" "host" {
  name          = "rack.hostilecity.local"
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

# Each tenant's port group tags its VLAN on the uplink; nothing on it may sniff, spoof a MAC or forge a source.
resource "vsphere_host_port_group" "tenant" {
  for_each = var.tenants

  name                = each.key
  host_system_id      = data.vsphere_host.host.id
  virtual_switch_name = var.virtual_switch
  vlan_id             = each.value

  allow_promiscuous      = false
  allow_mac_changes      = false
  allow_forged_transmits = false
}

output "port_groups" {
  value = { for name, pg in vsphere_host_port_group.tenant : name => pg.vlan_id }
}
