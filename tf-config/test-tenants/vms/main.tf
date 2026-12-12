# ACCESS-SEGMENTS-SPIKE (ADR 0021, OQ-15), runbook steps 7 and 8: three scratch VMs from the current image's OVA, as the VM
# account. a1 sits on t_scratch1 and b1 on t_scratch2; m1 starts on Protected Network and step 7 moves it into
# t_scratch1 by changing var.m1_network, to see whether ESXi changes the network in place. No DNS records, no fleet
# agent. A throwaway root with local state (docs/runbooks/tenant-spike.md).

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

module "placement" {
  source = "../../modules/placement"
}

locals {
  vms = { a1 = "t_scratch1", b1 = "t_scratch2", m1 = var.m1_network }
}

data "vsphere_network" "net" {
  for_each = toset(values(local.vms))

  name          = each.key
  datacenter_id = module.placement.datacenter_id
}

module "cloud_init" {
  source   = "../../modules/cloud-init"
  for_each = local.vms

  hostname   = "spike-${each.key}"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys
}

resource "vsphere_virtual_machine" "vm" {
  for_each = local.vms

  name             = "spike-${each.key}"
  datacenter_id    = module.placement.placement.datacenter_id
  resource_pool_id = module.placement.placement.resource_pool_id
  datastore_id     = module.placement.placement.datastore_id
  host_system_id   = module.placement.placement.host_system_id
  num_cpus         = 1
  memory           = 1024
  guest_id         = "debian11_64Guest" # what this ESXi accepts for Debian 13 (modules/vm)

  # Step 7 changes this for m1 and records whether the plan is an update in place or a replacement.
  network_interface {
    network_id = data.vsphere_network.net[each.value].id
  }

  ovf_deploy {
    local_ovf_path    = var.image_ovf
    disk_provisioning = "thin"
  }

  disk {
    label            = "disk0"
    size             = 20
    io_share_count   = 1000
    thin_provisioned = null
  }

  extra_config = {
    "guestinfo.metadata"          = base64encode(module.cloud_init[each.key].guestinfo.metadata)
    "guestinfo.metadata.encoding" = "base64"
    "guestinfo.userdata"          = base64encode(module.cloud_init[each.key].guestinfo.userdata)
    "guestinfo.userdata.encoding" = "base64"
  }

  lifecycle {
    ignore_changes = [extra_config] # as modules/vm: cloud-init clears the user data after first boot
  }
}

output "addresses" {
  description = "Each VM's address as VMware Tools reports it: a1 and m1 in 10.27.192.0/28, b1 in 10.27.192.16/28."
  value       = { for name, vm in vsphere_virtual_machine.vm : name => vm.default_ip_address }
}
