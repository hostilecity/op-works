# VM-ONE-SHAPE spike (#239), stage 2 and on: the two VMs of ../today converted to the one shape, ../module (the candidate
# modules/vm). Same state, ../shapes.tfstate. The conversion's plan must show only shape-imported's two moves; then the
# runbook's steps change one value at a time in spike.tfvars (docs/runbooks/vm-one-shape-spike.md).
#
# Run by hand from the laptop, never by the console, and never ../today again once this root has applied.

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

# As a console-created instance file would have it: ovf_path, guestinfo and the cloud-init module kept.
module "shape-created" {
  source = "../module"

  name       = "shape-created"
  placement  = module.placement.placement
  network_id = module.placement.network_ids.protected
  num_cpus   = var.created_num_cpus
  memory     = var.created_memory
  disk_gb    = var.created_disk_gb
  disk_label = var.created_disk_label
  ovf_path   = var.created_keeps_ovf_path ? var.image_ovf : null
  guestinfo  = module.cloud_init.guestinfo
  dns_zone   = "hostilecity.net"
}

# As each of the seven imported instance files would have it: source and disk_label changed, nothing else.
module "shape-imported" {
  source = "../module"

  name       = "shape-imported"
  placement  = module.placement.placement
  network_id = module.placement.network_ids.protected
  num_cpus   = var.imported_num_cpus
  memory     = var.imported_memory
  disk_gb    = var.imported_disk_gb
  disk_label = var.imported_disk_label
  dns_zone   = "hostilecity.net"
}

output "addresses" {
  value = { "shape-created" = module.shape-created.ipv4, "shape-imported" = module.shape-imported.ipv4 }
}
