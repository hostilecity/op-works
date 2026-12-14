# VM-ONE-SHAPE spike (#239), step 7: shape-created imported here in the one shape without ovf_path, at the addresses a
# TENANT-MOVE target root imports it at, then forgotten in ../shapes.tfstate by ../forget, in a move's order. Its own
# state, ../moved.tfstate. Records which disk label the import writes to state (docs/runbooks/vm-one-shape-spike.md).
#
# Run by hand from the laptop, never by the console.

terraform {
  backend "local" {
    path = "../moved.tfstate"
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

# As TENANT-MOVE writes a moved VM's file: no ovf_path and no cloud-init module, the label carried over.
module "shape-created" {
  source = "../module"

  name       = "shape-created"
  placement  = module.placement.placement
  network_id = module.placement.network_ids.protected
  num_cpus   = var.created_num_cpus
  memory     = var.created_memory
  disk_gb    = var.created_disk_gb
  disk_label = var.moved_disk_label
  dns_zone   = "hostilecity.net"
}

# As TENANT-MOVE's import_<vm>.tf has them.
import {
  to = module.shape-created.vsphere_virtual_machine.this
  id = "/ha-datacenter/vm/shape-created"
}

import {
  to = module.shape-created.cloudflare_record.this[0]
  id = var.created_record_id
}

output "address" {
  value = module.shape-created.ipv4
}
