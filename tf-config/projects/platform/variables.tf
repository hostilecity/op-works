# Plain values come from tf-config/shared.tfvars and the project's terraform.auto.tfvars, credentials from the console's
# worker or, by hand, the ignored terraform.tfvars, both through bin/tf (ADR 0012, see README).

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

# For VMs created from the Packer image with cloud-init: the console VM, and the Phase 0 spike VMs.

variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

variable "fleet_agent_version" {
  description = "Bare version, as 0.1.1. Checked by modules/cloud-init."
  type        = string
  default     = null
}

variable "fleet_server_url" {
  type    = string
  default = "https://fleet-vm.hostilecity.net"
}

variable "vsphere_allow_unverified_ssl" {
  description = "Skip checking the ESXi host's certificate. True for hand runs as before; the console's worker always sets false and trusts the pinned certificate instead (ADR 0012)."
  type        = bool
  default     = true
}

# Tenants (ACCESS-SEGMENTS, ADR 0021), from tf-config/generated/tenants.tfvars: this project's port group, by name.
variable "tenants" {
  description = "Tenants by project; only the name and interface are read here."
  type = map(object({
    name      = string
    interface = optional(string)
  }))
  default = {}
}
