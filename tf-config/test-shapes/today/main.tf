# VM-ONE-SHAPE spike (#239), stage 1: two throwaway VMs in today's two module shapes, so stage 2 (../one-shape) can prove
# a no-change conversion of each to the one shape (docs/runbooks/vm-one-shape-spike.md).
#
# - shape-created is deployed from the current image's OVA through today's modules/vm, as the console creates a VM.
# - shape-imported is deployed by hand in the ESXi host client, then imported here through modules/vm/imported, as the
#   seven VMs on main were in #102.
#
# Run by hand from the laptop, never by the console. Local state, shared with ../one-shape: ../shapes.tfstate. The state
# bucket's account reaches only projects/ and tenants/, and nothing here belongs in it. Records shape-created-vm and
# shape-imported-vm in hostilecity.net. Nothing else is read or written.

terraform {
  backend "local" {
    path = "../shapes.tfstate"
  }

  required_providers {
    # Exactly what the worker and the projects' lock files use, so the spike proves the provider they run.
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

  hostname   = "shape-created"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys
}

# As a console-created instance file has it today.
module "shape-created" {
  source = "../../modules/vm"

  name       = "shape-created"
  placement  = module.placement.placement
  network_id = module.placement.network_ids.protected
  num_cpus   = var.created_num_cpus
  memory     = var.created_memory
  disk_gb    = var.created_disk_gb
  ovf_path   = var.image_ovf
  guestinfo  = module.cloud_init.guestinfo
  dns_zone   = "hostilecity.net"
}

# As the seven imported instance files have it today.
module "shape-imported" {
  source = "../../modules/vm/imported"

  name       = "shape-imported"
  placement  = module.placement.placement
  network_id = module.placement.network_ids.protected
  num_cpus   = var.imported_num_cpus
  memory     = var.imported_memory
  disk_gb    = var.imported_disk_gb
  dns_zone   = "hostilecity.net"
}

# As #102's reimport.tf did. The host client puts the VM in the standalone host's only datacenter (R103-3).
import {
  to = module.shape-imported.vsphere_virtual_machine.vm
  id = "/ha-datacenter/vm/shape-imported"
}

output "addresses" {
  value = { "shape-created" = module.shape-created.ipv4, "shape-imported" = module.shape-imported.ipv4 }
}
