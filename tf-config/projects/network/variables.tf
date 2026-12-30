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
  description = "OPNsense's interface for each network: public, protected and private, and vpn, the owner's VPN, which rules may come from."
  type        = map(string)
  default     = {}
  # A group's net, such as wireguard's or openvpn's, isn't one to rely on (OPNsense's docs).
  validation {
    condition     = can(regex("^opt[0-9]+$", lookup(var.network_interfaces, "vpn", "opt0")))
    error_message = "network_interfaces.vpn is the VPN's own interface (Interfaces, Assignments: opt and a number), not a group's."
  }
  # Another network's interface would let that network in under the VPN's name: a legacy network's, WAN's, or a tenant's. Checked at
  # every plan, so also when a tenant is given the number later.
  validation {
    condition = !contains(concat(
      [for name, on in var.network_interfaces : on if name != "vpn"],
      [for tenant in values(var.tenants) : tenant.interface if tenant.interface != null],
      [var.wan_interface]
    ), lookup(var.network_interfaces, "vpn", ""))
    error_message = "network_interfaces.vpn is another network's interface: a tenant's (tf-config/generated/tenants.tfvars), WAN's or a legacy network's. Set it to the VPN's own (Interfaces, Assignments)."
  }
}

variable "wan_interface" {
  description = "OPNsense's WAN interface, where internet grants come in."
  type        = string
  default     = "wan"
}

# shared.tfvars sets these for every project; this one doesn't use them, and declares them so Terraform doesn't warn.

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

variable "fleet_agent_version" {
  type    = string
  default = null
}

# Tenants (ACCESS-SEGMENTS, ADR 0021): the generated file's map, where SSH into tenants comes from, and what every
# tenant may reach besides DNS and time (and a public tenant's web, ADR 0024), which the owner keeps in
# networks.auto.tfvars (docs/runbooks/console-setup.md).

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
  description = "Destinations every tenant reaches besides DNS and time, whatever its posture, such as the fleet agent's API."
  type = map(object({
    net      = string
    port     = string
    protocol = string
  }))
  default = {}
}
