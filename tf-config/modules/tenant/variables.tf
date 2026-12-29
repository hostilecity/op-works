variable "name" {
  description = "The tenant's interface name, t_<project>, or t_<project>_<posture>: OPNsense's description for its interface and objects."
  type        = string
  validation {
    condition     = can(regex("^t_[a-z][a-z0-9_]{0,33}$", var.name))
    error_message = "A tenant's name is t_ then its project, lower case, with _ for -."
  }
}

variable "alias" {
  description = "The tenant's network alias: opw_t_<project>, or one made for it with a hash last, under 32 characters."
  type        = string
  validation {
    condition     = can(regex("^opw_[a-z][a-z0-9_]{0,26}$", var.alias))
    error_message = "A tenant's alias is opw_ then lower-case letters, digits and _, under 32 characters."
  }
}

variable "posture" {
  description = "The tenant's posture: public, protected or private. Only public has HTTP and HTTPS out built in (ADR 0024)."
  type        = string
  validation {
    condition     = contains(["public", "protected", "private"], var.posture)
    error_message = "A tenant's posture is public, protected or private."
  }
}

variable "parent" {
  description = "OPNsense's device the VLAN is tagged on, the posture's (igb1, igb2, igb3)."
  type        = string
}

variable "vlan" {
  description = "The tenant's VLAN ID."
  type        = number
  validation {
    condition     = var.vlan >= 2 && var.vlan <= 4094
    error_message = "A VLAN ID is 2-4094."
  }
}

variable "subnet" {
  description = "The tenant's /28."
  type        = string
  validation {
    condition     = can(cidrsubnet(var.subnet, 0, 0)) && endswith(var.subnet, "/28") && try(cidrsubnet(var.subnet, 0, 0) == var.subnet, false)
    error_message = "A tenant's subnet is a /28."
  }
}

variable "gateway" {
  description = "OPNsense's address on the /28: its first usable one."
  type        = string
  validation {
    condition     = try(var.gateway == cidrhost(var.subnet, 1), false)
    error_message = "A tenant's gateway is the first usable address of its /28."
  }
}

variable "pool" {
  description = "The first and last addresses Kea hands out."
  type        = list(string)
  validation {
    condition     = length(var.pool) == 2 && try(var.pool[0] == cidrhost(var.subnet, 2) && var.pool[1] == cidrhost(var.subnet, 14), false)
    error_message = "A tenant's pool is the /28's addresses after the gateway: .2 to .14 of it."
  }
}

variable "interface" {
  description = "OPNsense's identifier for the tenant's assigned interface (opt9), once the worker has assigned it; null before."
  type        = string
  default     = null
  validation {
    condition     = var.interface == null || can(regex("^opt[0-9]{1,3}$", var.interface))
    error_message = "A tenant's interface is an optN identifier: the console never touches lan, wan or another named interface."
  }
}

variable "management" {
  description = "Where SSH into every tenant comes from (the worker's Ansible, the runner's Kamal), by name: OPNsense's interface for that network and the network itself (a CIDR or alias)."
  type = map(object({
    interface = string
    net       = string
  }))
  validation {
    condition     = length(var.management) > 0 && alltrue([for m in values(var.management) : can(regex("^[a-z][a-z0-9_]*$", m.interface)) && (can(cidrhost(m.net, 0)) || can(regex("^[A-Za-z0-9_]+$", m.net)))])
    error_message = "Set tenant_management in the network project's networks.auto.tfvars: at least the network the console's worker runs on, and its OPNsense interface (lan)."
  }
}

variable "baseline" {
  description = "Destinations every tenant reaches besides DNS and time (and a public tenant's web), whatever its posture: by name, a net (address, CIDR or alias), port and protocol."
  type = map(object({
    net      = string
    port     = string
    protocol = string
  }))
  default = {}
  validation {
    condition     = alltrue([for b in values(var.baseline) : contains(["TCP", "UDP", "TCP/UDP"], b.protocol)])
    error_message = "A baseline destination's protocol is TCP, UDP or TCP/UDP."
  }
}

variable "private_networks" {
  description = "The alias of the private networks, which a public tenant never reaches (the network project's tenants.tf)."
  type        = string
}

variable "tenant_networks" {
  description = "The alias of every tenant's network and the old private one, where the time rule doesn't lead (the network project's tenants.tf)."
  type        = string
}

variable "sequence" {
  description = "Where the tenant's rules start, before the console's grants (5000)."
  type        = number
  default     = 4100
}
