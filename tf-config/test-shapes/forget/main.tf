# VM-ONE-SHAPE spike (#239), step 7: ../one-shape without shape-created, which a removed block forgets once ../moved
# has imported it, as a TENANT-MOVE source root does after the target's import. Same state, ../shapes.tfstate
# (docs/runbooks/vm-one-shape-spike.md).
#
# Run by hand from the laptop, never by the console. Once this root has applied, run neither ../today nor ../one-shape.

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

# As a TENANT-MOVE source root forgets a moved VM: its whole module, never destroyed.
removed {
  from = module.shape-created

  lifecycle {
    destroy = false
  }
}

output "addresses" {
  value = { "shape-imported" = module.shape-imported.ipv4 }
}
