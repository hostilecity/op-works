variable "name" {
  description = "The instance's name."
  type        = string
}

variable "host" {
  description = "The instance's DNS name, which OPNsense resolves."
  type        = string
}

variable "host_alias" {
  description = "The host alias's name: opw_..., letters, digits and _, under 32 characters."
  type        = string
  validation {
    condition     = can(regex("^opw_[A-Za-z0-9_]{1,27}$", var.host_alias))
    error_message = "An alias is opw_ then letters, digits and _, 31 characters at most."
  }
}

variable "network" {
  description = "The instance's network: public, protected or private (legacy), or tenant."
  type        = string
}

variable "tenant" {
  description = "The instance's tenant (its project), when network is tenant; null on a legacy network."
  type        = string
  default     = null
  validation {
    condition     = (var.tenant == null) == (var.network != "tenant")
    error_message = "Set tenant exactly when network is tenant."
  }
}

variable "tenants" {
  description = "Each ready tenant by project: its OPNsense interface (optN), its /28's alias and its posture (the network project's local.tenant_access)."
  type = map(object({
    interface = string
    alias     = string
    posture   = string
  }))
  default = {}
  validation {
    condition     = alltrue(concat([for g in var.grants : contains(keys(var.tenants), g.source) if g.from == "tenant"], var.tenant == null ? [] : [contains(keys(var.tenants), var.tenant)]))
    error_message = "A tenant these rules use isn't ready: it has no interface in tf-config/generated/tenants.tfvars."
  }
  # The posture's limits (ADR 0024, amending ADR 0021 section 2), enforced here as well as by the console's form and the
  # generated access file: a VM in a protected tenant takes no grant from the internet, and one in a private tenant takes
  # grants only from protected tenants (never a public or private tenant, a legacy network, a VM on one or the internet).
  validation {
    condition     = var.tenant == null ? true : (try(var.tenants[var.tenant].posture, "") == "private" ? alltrue([for g in var.grants : g.from == "tenant" && try(var.tenants[g.source].posture, "") == "protected"]) : (try(var.tenants[var.tenant].posture, "") == "protected" ? length([for g in var.grants : g.id if g.from == "internet"]) == 0 : true))
    error_message = "This VM's tenant's posture refuses these grants: a protected tenant takes none from the internet, a private one only grants from protected tenants."
  }
}

variable "interfaces" {
  description = "OPNsense's interface for each network (network_interfaces in the network project's networks.auto.tfvars)."
  type        = map(string)
  validation {
    condition     = alltrue([for n in concat(var.network == "tenant" ? [] : [var.network], [for g in var.grants : g.from == "network" ? g.source : g.source_network if contains(["network", "instance"], g.from)]) : can(regex("^[a-z][a-z0-9_]*$", lookup(var.interfaces, n, "")))])
    error_message = "Set network_interfaces in tf-config/projects/network/networks.auto.tfvars: OPNsense's interface (lan, opt1, ...) for each network these rules use."
  }
}

variable "wan_interface" {
  description = "OPNsense's WAN interface, where internet grants come in."
  type        = string
  default     = "wan"
}

variable "sequence" {
  description = "Where the console's rules go among OPNsense's: after the owner's own, before any block that follows."
  type        = number
  default     = 5000
}

variable "exposures" {
  description = "By name: the port alias's name, its ports (5432, or 8000:8010 for a range), and TCP, UDP or TCP/UDP."
  type = map(object({
    alias    = string
    ports    = list(string)
    protocol = string
  }))
  default = {}
  validation {
    condition     = alltrue([for e in values(var.exposures) : contains(["TCP", "UDP", "TCP/UDP"], e.protocol) && length(e.ports) > 0 && can(regex("^opw_[A-Za-z0-9_]{1,27}$", e.alias))])
    error_message = "Each exposure needs at least one port, a protocol of TCP, UDP or TCP/UDP, and an opw_ alias."
  }
}

variable "grants" {
  description = "Who may reach each exposure: from an instance (source, source_host, source_alias, source_network), a network (source), a tenant (source, its project) or the internet (wan_port)."
  type = list(object({
    id             = string
    exposure       = string
    from           = string
    source         = optional(string)
    source_host    = optional(string)
    source_alias   = optional(string)
    source_network = optional(string)
    wan_port       = optional(number)
  }))
  default = []
  validation {
    condition     = alltrue([for g in var.grants : contains(["instance", "network", "tenant", "internet"], g.from)])
    error_message = "A grant is from an instance, a network, a tenant or the internet."
  }
}

variable "egress" {
  description = "Aliases made in OPNsense this instance may reach outbound, with ports and protocol (ACCESS-EGRESS)."
  type = list(object({
    id       = string
    alias    = string
    ports    = string
    protocol = string
  }))
  default = []
}
