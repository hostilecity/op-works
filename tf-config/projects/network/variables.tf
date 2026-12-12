# Credential-bound: only the worker (or bin/tf, by hand) sets these; a committed value fails the console's runs.

variable "opnsense_url" {
  description = "OPNsense's address, https://, from the OPNsense integration."
  type        = string
  sensitive   = true
}

variable "opnsense_api_key" {
  type      = string
  sensitive = true
}

variable "opnsense_api_secret" {
  type      = string
  sensitive = true
}

# Which OPNsense interface each network's subnet is on (lan, opt1, ...), and WAN's: in networks.auto.tfvars, which the
# owner keeps (docs/runbooks/console-setup.md). The access files use them for every rule.

variable "network_interfaces" {
  description = "OPNsense's interface for each network: public, protected and private."
  type        = map(string)
  default     = {}
}

variable "wan_interface" {
  description = "OPNsense's WAN interface, where internet grants come in."
  type        = string
  default     = "wan"
}

# shared.tfvars sets these for every project; this one doesn't use them, and declares them so Terraform doesn't warn.

variable "cloudflare_zone_id" {
  type    = string
  default = null
}

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

variable "fleet_agent_version" {
  type    = string
  default = null
}

# Tenants (ACCESS-SEGMENTS, ADR 0021): the generated file's map, where SSH into tenants comes from, and what every
# tenant may reach besides DNS, time and the web, which the owner keeps in networks.auto.tfvars
# (docs/runbooks/console-setup.md).

variable "tenants" {
  description = "Tenants by project, from tf-config/generated/tenants.tfvars."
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
  }))
  default = {}
}

variable "tenant_management" {
  description = "Where SSH into every tenant comes from, by name: OPNsense's interface and the network (modules/tenant)."
  type = map(object({
    interface = string
    net       = string
  }))
  default = {}
}

variable "tenant_baseline" {
  description = "Destinations every tenant reaches besides DNS, time and the web, such as the fleet agent's API."
  type = map(object({
    net      = string
    port     = string
    protocol = string
  }))
  default = {}
}
