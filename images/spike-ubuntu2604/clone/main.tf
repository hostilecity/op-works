# UBI-SPIKE's one clone, from the spike's OVA with the cloud-init a new VM gets. spike.py applies and destroys it, with
# its own state in ../out: never one of the homelab's states.

terraform {
  required_version = ">= 1.9"

  backend "local" {}

  required_providers {
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "~> 2.12"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
  }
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
  type    = bool
  default = false
}

variable "name" {
  type = string
}

variable "network" {
  type = string
}

variable "guest_id" {
  type = string
}

variable "image_ovf" {
  type = string
}

variable "ssh_public_key" {
  type = string
}

variable "disk_gb" {
  type    = number
  default = 30
}

provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = var.vsphere_allow_unverified_ssl
  api_timeout          = 10
}

# modules/vm declares the DNS record's provider. The clone has no record, so this stand-in is never used.
provider "cloudflare" {
  api_token = "0000000000000000000000000000000000000000"
}

module "placement" {
  source = "../../../tf-config/modules/placement"

  tenant_port_group = var.network # any port group, by name
}

module "cloud_init" {
  source = "../../../tf-config/modules/cloud-init"

  hostname = var.name
  ssh_keys = [var.ssh_public_key]
}

module "vm" {
  source = "../../../tf-config/modules/vm"

  name       = var.name
  placement  = module.placement.placement
  network_id = module.placement.tenant_network_id
  num_cpus   = 1
  memory     = 2048
  disk_gb    = var.disk_gb
  disk_label = "disk0"
  guest_id   = var.guest_id
  ovf_path   = var.image_ovf
  dns_zone   = null
  dns_record = false
  guestinfo  = module.cloud_init.guestinfo
}

output "address" {
  value = module.vm.ipv4
}
