variable "tenant" {
  description = "The tenant (its name, a ready new tenant's) whose rules these are."
  type        = string
}

variable "tenants" {
  description = "Each ready tenant's network by its key, which is the tenant's name or <tenant>/<posture>: its OPNsense interface (optN), its /28's alias and its posture (the network project's local.tenant_access)."
  type = map(object({
    interface = string
    alias     = string
    posture   = string
  }))
  validation {
    condition = alltrue(concat(
      [for v in values(var.vms) : contains(keys(var.tenants), coalesce(v.rail, var.tenant))],
      [for e in var.egress : contains(keys(var.tenants), coalesce(e.rail, var.tenant))],
      [for r in var.rules : contains(keys(var.tenants), coalesce(r.source, "-")) if r.from == "tenant"],
      [for o in var.openings : contains(keys(var.tenants), o.rail)]
    ))
    error_message = "A tenant these rules use isn't ready: it has no interface in tf-config/generated/tenants.tfvars."
  }
  # The posture's limits (ADR 0024, amending ADR 0021 section 2), enforced here as well as by the console's form and the
  # generated file: a protected tenant takes no rule from the internet, and a private one takes rules only from
  # protected tenants (never a public or private tenant, a legacy network, the VPN, a VM on one or the internet). One target at a
  # time, by the network its VM is on (ADR 0026).
  validation {
    condition = alltrue(flatten([for r in var.rules : [for t in r.targets : (
      try(var.tenants[coalesce(var.vms[t.vm].rail, var.tenant)].posture, "") == "private" ? r.from == "tenant" && try(var.tenants[coalesce(r.source, "-")].posture, "") == "protected" :
      try(var.tenants[coalesce(var.vms[t.vm].rail, var.tenant)].posture, "") == "protected" ? r.from != "internet" : true
    )]]))
    error_message = "This tenant's posture refuses these rules: a protected tenant takes none from the internet, a private one only rules from protected tenants."
  }
  # Between its own rails, one way (var.openings). Checked here, since a check there of what is here would be a cycle.
  validation {
    condition = alltrue([for o in var.openings : contains(["public>protected", "protected>private"], join(">", [
      try(var.tenants[o.rail].posture, ""), try(var.tenants[coalesce(var.vms[o.vm].rail, var.tenant)].posture, "")
    ]))])
    error_message = "An opening goes from a public rail to a protected one, or from a protected one to a private one."
  }
}

variable "interfaces" {
  description = "OPNsense's interface for each legacy network, and the VPN's (network_interfaces in the network project's networks.auto.tfvars)."
  type        = map(string)
  validation {
    condition     = alltrue([for r in var.rules : can(regex("^[a-z][a-z0-9_]*$", lookup(var.interfaces, coalesce(r.from == "network" ? r.source : r.source_network, "-"), ""))) if contains(["network", "instance"], r.from)])
    error_message = "Set network_interfaces in tf-config/projects/network/networks.auto.tfvars: OPNsense's interface (lan, opt1, ...) for each network these rules use."
  }
}

variable "wan_interface" {
  description = "OPNsense's WAN interface, where rules from the internet come in."
  type        = string
  default     = "wan"
}

variable "sequence" {
  description = "Where the console's rules go among OPNsense's: after the owner's own, before any block that follows."
  type        = number
  default     = 5000
}

variable "vms" {
  description = "The tenant's VMs a rule targets, by name: DNS name, host alias, and the exposed ports targeted (alias, ports such as 5432 or 8000:8010, and TCP, UDP or TCP/UDP), copied in so the file stands alone. rail: the key in tenants of the network it is on, when that isn't the tenant's name."
  type = map(object({
    rail       = optional(string)
    host       = string
    host_alias = string
    ports = map(object({
      alias    = string
      ports    = list(string)
      protocol = string
    }))
  }))
  default = {}
  validation {
    condition     = alltrue([for v in values(var.vms) : can(regex("^opw_[A-Za-z0-9_]{1,27}$", v.host_alias)) && alltrue([for p in values(v.ports) : contains(["TCP", "UDP", "TCP/UDP"], p.protocol) && length(p.ports) > 0 && can(regex("^opw_[A-Za-z0-9_]{1,27}$", p.alias))])])
    error_message = "Each VM needs an opw_ host alias, and each port at least one port, a protocol of TCP, UDP or TCP/UDP, and an opw_ alias."
  }
  validation {
    condition     = alltrue([for v in values(var.vms) : startswith(coalesce(v.rail, "${var.tenant}/"), "${var.tenant}/")])
    error_message = "A VM's rail is one of its own tenant's: <tenant>/<posture>."
  }
}

variable "rules" {
  description = "Inbound rules: a source (a tenant, a legacy network, the network vpn, a VM on one with its DNS name and network, or the internet) and its targets, each one VM's exposed port, keyed by a stable id; a legacy VM's targets name their source alias, an internet rule's their own WAN port. A note is the owner's, for the reader only."
  type = list(object({
    id             = string
    from           = string
    source         = optional(string)
    source_host    = optional(string)
    source_network = optional(string)
    note           = optional(string)
    targets = list(object({
      id           = string
      vm           = string
      port         = string
      source_alias = optional(string)
      wan_port     = optional(number)
    }))
  }))
  default = []
  validation {
    condition     = alltrue([for r in var.rules : contains(["instance", "network", "tenant", "internet"], r.from) && length(r.targets) > 0])
    error_message = "A rule is from a tenant, a network, a VM or the internet, and has at least one target."
  }
  validation {
    condition     = alltrue(flatten([for r in var.rules : [for t in r.targets : contains(keys(try(var.vms[t.vm].ports, {})), t.port)]]))
    error_message = "Every target is a port the file declares on one of its VMs."
  }
  validation {
    condition     = length(flatten([for r in var.rules : [for t in r.targets : t.id]])) == length(distinct(flatten([for r in var.rules : [for t in r.targets : t.id]])))
    error_message = "A target's id is used twice."
  }
  validation {
    condition = alltrue(flatten([for r in var.rules : [for t in r.targets : (
      r.from == "internet" ? try(t.wan_port >= 1 && t.wan_port <= 65535, false) :
      (r.from == "instance" ? can(regex("^opw_[A-Za-z0-9_]{1,27}$", t.source_alias)) && r.source_host != null : true)
    )]]))
    error_message = "A target from the internet takes a WAN port, 1 to 65535; one from a VM on a legacy /24 an opw_ source alias, and its rule the VM's DNS name."
  }
  validation {
    condition     = length(flatten([for r in var.rules : [for t in r.targets : t.wan_port] if r.from == "internet"])) == length(distinct(flatten([for r in var.rules : [for t in r.targets : t.wan_port] if r.from == "internet"])))
    error_message = "Each target from the internet takes a WAN port of its own."
  }
  # A port forward goes to one port: an internet target's port is a single port, never a range or a list.
  validation {
    condition     = alltrue(flatten([for r in var.rules : [for t in r.targets : can(regex("^[0-9]+$", try(var.vms[t.vm].ports[t.port].ports[0], "-"))) && length(try(var.vms[t.vm].ports[t.port].ports, [])) == 1] if r.from == "internet"]))
    error_message = "A target from the internet is a port of one port, not a range or a list."
  }
}

# What the tenant's rails open to each other (ADR 0026 section 4), one way: Public to Protected to Private, and never from
# Public to Private. The console refuses the same (Generated::TenantAccessFile).
variable "openings" {
  description = "Exposed ports that every instance of another of the tenant's rails reaches: the rail in front, by its key in tenants, and the VM and port behind it."
  type = list(object({
    id   = string
    rail = string
    vm   = string
    port = string
  }))
  default = []
  validation {
    condition     = alltrue([for o in var.openings : o.rail == var.tenant || startswith(o.rail, "${var.tenant}/")])
    error_message = "An opening is between two rails of one tenant."
  }
  validation {
    condition     = alltrue([for o in var.openings : contains(keys(try(var.vms[o.vm].ports, {})), o.port)])
    error_message = "Every opening is to a port the file declares on one of its VMs."
  }
  validation {
    condition     = length(var.openings) == length(distinct([for o in var.openings : o.id]))
    error_message = "An opening's id is used twice."
  }
}

variable "egress" {
  description = "Aliases made in OPNsense the tenant's VMs may reach outbound, with ports and protocol (ACCESS-EGRESS), and the owner's note. rail: the network they are on, as in vms."
  type = list(object({
    id       = string
    rail     = optional(string)
    alias    = string
    ports    = string
    protocol = string
    note     = optional(string)
  }))
  default = []
  # An alias the owner made in OPNsense, never the console's own (opw_) or a word a rule reads as something else.
  validation {
    condition = alltrue([for e in var.egress : (
      can(regex("^[A-Za-z][A-Za-z0-9_]{0,30}$", e.alias)) && !startswith(e.alias, "opw_") && !can(regex("^(?i)(any|self|(lan|wan|opt[0-9]+|lo[0-9]*)(ip)?)$", e.alias)) &&
      can(regex("^[0-9]+(:[0-9]+)?$", e.ports)) && contains(["TCP", "UDP", "TCP/UDP"], e.protocol)
    )])
    error_message = "Each outbound rule is to an alias the owner made in OPNsense (not opw_), on a port or a range such as 443 or 8000:8010, over TCP, UDP or TCP/UDP."
  }
  validation {
    condition     = alltrue([for e in var.egress : startswith(coalesce(e.rail, "${var.tenant}/"), "${var.tenant}/")])
    error_message = "An outbound rule's rail is one of its own tenant's: <tenant>/<posture>."
  }
}
