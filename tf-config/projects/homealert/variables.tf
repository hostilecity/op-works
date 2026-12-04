# Shared values come from tf-config/terraform.tfvars through bin/tf (see README).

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

variable "cloudflare_api_token" {
  type      = string
  sensitive = true
}

variable "cloudflare_zone_id" {
  description = "This project's DNS zone (FR-S.7). Every project uses hostilecity.net for now."
  type        = string
}

variable "local_ovf_path" {
  description = "OVF source of the VMs deployed before the Packer image."
  type        = string
}

variable "vsphere_allow_unverified_ssl" {
  description = "Skip checking the ESXi host's certificate. True for hand runs as before; the console's worker always sets false and trusts the pinned certificate instead (ADR 0012)."
  type        = bool
  default     = true
}
