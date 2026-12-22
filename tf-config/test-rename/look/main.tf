# Before anything is made: whether a VM of the spike's name is on the host already. Only looked at, never applied: a plan
# that works found one, and one that fails with "not found" didn't.

terraform {
  required_version = "~> 1.17.0"

  backend "local" {
    path = "../out/look.tfstate"
  }

  required_providers {
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "2.12.0"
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
  default = true
}

variable "name" {
  type = string

  validation {
    condition     = contains(["spike-old", "spike-new"], var.name)
    error_message = "Only the spike's own names."
  }
}

module "placement" {
  source = "../../modules/placement"
}

data "vsphere_virtual_machine" "found" {
  name          = var.name
  datacenter_id = module.placement.datacenter_id
}
