# Credential-bound: only the worker (or bin/tf, by hand) sets these; a committed value fails the console's runs.

variable "vsphere_server" {
  type = string
}

variable "vsphere_user" {
  type = string
}

variable "vsphere_password" {
  type      = string
  sensitive = true
}

variable "vsphere_allow_unverified_ssl" {
  type    = bool
  default = false
}

# The generated tenants file (tf-config/generated/tenants.tfvars, ADR 0021): each tenant by project. This root reads
# its name, vSwitch and VLAN; the network project the rest.
variable "tenants" {
  description = "Tenants' networks (rails, ADR 0026), from tf-config/generated/tenants.tfvars: by the tenant's name, or <tenant>/<posture> with its tenant and alias, which are otherwise the key and opw_<name>."
  type = map(object({
    name      = string
    posture   = string
    vlan      = number
    subnet    = string
    gateway   = string
    pool      = list(string)
    parent    = string
    vswitch   = string
    interface = optional(string)
    tenant    = optional(string)
    alias     = optional(string)
  }))
  default = {}
  validation {
    condition     = alltrue([for t in values(var.tenants) : can(regex("^t_[a-z][a-z0-9_]{0,33}$", t.name)) && t.vlan >= 2 && t.vlan <= 4094])
    error_message = "Each tenant's port group is t_<project>, or t_<project>_<posture>, and its VLAN 2-4094."
  }
}

# shared.tfvars and the fleet agent file set these for every project; this one doesn't use them, and declares them so
# Terraform doesn't warn.

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

variable "fleet_agent_version" {
  type    = string
  default = null
}
