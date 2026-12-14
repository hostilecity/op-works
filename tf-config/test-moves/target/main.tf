# TENANT-MOVE spike (#240), the target: the two VMs as a move's target root writes them, in the one shape on the scratch
# tenant's port group, without ovf_path, guestinfo or cloud-init, with disk_label "Hard disk 1", and imported by
# import blocks in the same apply that moves their cards (docs/runbooks/tenant-move-spike.md).
#
# Plan this root only as the runbook's steps say, once both record IDs are set. Local state of its own:
# ../target.tfstate.

terraform {
  backend "local" {
    path = "../target.tfstate"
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

  tenant_port_group = var.target_port_group
}

# As the console writes a moved VM's file (Generated::InstanceFile, MoveRequest#target_values).
module "move-created" {
  source = "../../modules/vm"

  name       = "move-created"
  placement  = module.placement.placement
  network_id = module.placement.tenant_network_id
  num_cpus   = 1
  memory     = 2048
  disk_gb    = var.created_disk_gb
  disk_label = "Hard disk 1"
  dns_zone   = "hostilecity.net"
}

module "move-imported" {
  source = "../../modules/vm"

  name       = "move-imported"
  placement  = module.placement.placement
  network_id = module.placement.tenant_network_id
  num_cpus   = var.imported_num_cpus
  memory     = 2048
  disk_gb    = var.imported_disk_gb
  disk_label = "Hard disk 1"
  dns_zone   = "hostilecity.net"
}

# As the console writes import_<vm>.tf (Generated::MoveFiles::ImportFile). The record IDs come from spike.tfvars: a plan
# without them stops at the null ID, before anything is planned.
import {
  to = module.move-created.vsphere_virtual_machine.this
  id = "/ha-datacenter/vm/move-created"
}

import {
  to = module.move-created.cloudflare_record.this[0]
  id = var.created_record_id
}

import {
  to = module.move-imported.vsphere_virtual_machine.this
  id = "/ha-datacenter/vm/move-imported"
}

import {
  to = module.move-imported.cloudflare_record.this[0]
  id = var.imported_record_id
}

output "addresses" {
  value = { "move-created" = module.move-created.ipv4, "move-imported" = module.move-imported.ipv4 }
}
