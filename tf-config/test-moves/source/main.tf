# TENANT-MOVE spike (#240), the source: two throwaway VMs in a legacy-style root, on Protected Network, as a move finds
# them (docs/runbooks/tenant-move-spike.md).
#
# - move-created is deployed from the current image's OVA through modules/vm, as the console creates a VM (disk0).
# - move-imported is deployed by hand in the ESXi host client, then imported here, as the seven VMs on main were in
#   #102 ("Hard disk 1").
#
# Run by hand from the laptop, never by the console. Local state, shared with ../forget: ../source.tfstate. The state
# bucket's account reaches only projects/ and tenants/, and nothing here belongs in it. Records move-created-vm and
# move-imported-vm in hostilecity.net. Nothing else is read or written.

terraform {
  backend "local" {
    path = "../source.tfstate"
  }

  required_providers {
    # Exactly what the worker and the roots' lock files use, so the spike proves the provider they run.
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "2.12.0"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "4.52.8"
    }
  }
}

provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = var.vsphere_allow_unverified_ssl
  api_timeout          = 10
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

module "placement" {
  source = "../../modules/placement"
}

module "cloud_init" {
  source = "../../modules/cloud-init"

  hostname   = "move-created"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys
}

# As a console-created instance file has it.
module "move-created" {
  source = "../../modules/vm"

  name       = "move-created"
  placement  = module.placement.placement
  network_id = module.placement.network_ids.protected
  num_cpus   = 1
  memory     = 2048
  disk_gb    = var.created_disk_gb
  disk_label = "disk0"
  ovf_path   = var.image_ovf
  guestinfo  = module.cloud_init.guestinfo
  dns_zone   = "hostilecity.net"
}

# As an imported instance file has it.
module "move-imported" {
  source = "../../modules/vm"

  name       = "move-imported"
  placement  = module.placement.placement
  network_id = module.placement.network_ids.protected
  num_cpus   = var.imported_num_cpus
  memory     = 2048
  disk_gb    = var.imported_disk_gb
  disk_label = "Hard disk 1"
  dns_zone   = "hostilecity.net"
}

# As #102's reimport.tf did. The host client puts the VM in the standalone host's only datacenter (R103-3).
import {
  to = module.move-imported.vsphere_virtual_machine.this
  id = "/ha-datacenter/vm/move-imported"
}

output "addresses" {
  value = { "move-created" = module.move-created.ipv4, "move-imported" = module.move-imported.ipv4 }
}
