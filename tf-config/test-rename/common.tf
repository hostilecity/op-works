# The rename and volume-delete spike (INSTANCE-RENAME, VOLUME-DELETE-ATTACHED): throwaway stages the owner runs by hand with
# ./spike.sh (docs/runbooks/rename-and-volume-delete-spike.md), never from the console and never in the state bucket.
# before/, after/, cbd/ and gone/ are one VM's configuration at each stage; they link this file and share one local
# state. Every name is written here, not given: nothing in these roots can name a real instance, record or volume.

terraform {
  required_version = "~> 1.17.0"

  backend "local" {
    path = "../out/spike.tfstate"
  }

  # Exactly the versions main's roots lock: the answers are about these.
  required_providers {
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

# Read only: where to put the VM.
module "placement" {
  source = "../../modules/placement"
}

variable "vsphere_server" {
  type      = string
  sensitive = true
}

variable "vsphere_user" {
  type      = string
  sensitive = true
}

variable "vsphere_password" {
  type      = string
  sensitive = true
}

variable "vsphere_allow_unverified_ssl" {
  description = "True for hand runs, as in the tenants' roots."
  type        = bool
  default     = true
}

variable "cloudflare_api_token" {
  description = "Used only with dns_zone. The default isn't a token: it has the shape the provider asks for."
  type        = string
  sensitive   = true
  default     = "0000000000000000000000000000000000000000"
}

variable "dns_zone" {
  description = "Null: no DNS record at all. A zone's name: spike-old-vm and spike-new-vm are made and removed in it."
  type        = string
  default     = null
}

variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "admin_ssh_public_keys" {
  type = list(string)
}

variable "image_ovf" {
  description = "A local copy of the image's OVA."
  type        = string
}

variable "guest_id" {
  type    = string
  default = "debian11_64Guest"
}

locals {
  # The VM's settings, but for its name, volume and image, the same at every stage.
  network_id = module.placement.network_ids.protected
  # ESXi's static range, its far end: the console gives addresses out from the start.
  mac_address = "00:50:56:3f:ff:01"
  # The volume's own folder, which no instance has.
  volume_path = "volumes/spike-rename/data.vmdk"
}
