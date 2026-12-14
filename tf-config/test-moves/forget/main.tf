# TENANT-MOVE spike (#240): ../source once both VMs have moved, as a move's source root is after its commit: their
# instance files gone, and a removed block per VM that forgets it, never destroys it (Generated::MoveFiles::RemovedFile).
# Same state, ../source.tfstate (docs/runbooks/tenant-move-spike.md). Once this root has applied, never run ../source.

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

removed {
  from = module.move-created

  lifecycle {
    destroy = false
  }
}

removed {
  from = module.move-imported

  lifecycle {
    destroy = false
  }
}
