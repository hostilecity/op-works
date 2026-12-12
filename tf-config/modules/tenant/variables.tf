variable "name" {
  description = "The tenant's interface name, t_<project>: OPNsense's description for its interface and objects."
  type        = string
  validation {
    condition     = can(regex("^t_[a-z][a-z0-9_]{0,23}$", var.name))
    error_message = "A tenant's name is t_ then its project, lower case, with _ for -."
  }
}

variable "alias" {
  description = "The tenant's network alias: opw_t_<project>, under 32 characters."
  type        = string
  validation {
    condition     = can(regex("^opw_t_[a-z][a-z0-9_]{0,23}$", var.alias))
    error_message = "A tenant's alias is opw_t_ then its project."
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
    condition     = can(cidrhost(var.subnet, 0)) && endswith(var.subnet, "/28")
    error_message = "A tenant's subnet is a /28."
  }
}

variable "gateway" {
  description = "OPNsense's address on the /28: its first usable one."
  type        = string
}

variable "pool" {
  description = "The first and last addresses Kea hands out."
  type        = list(string)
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

variable "platform_interface" {
  description = "The platform tenant's interface (lan), where SSH into the tenant comes from."
  type        = string
}

variable "platform_subnet" {
  description = "The platform tenant's /24."
  type        = string
}

variable "baseline" {
  description = "Destinations every tenant reaches besides DNS, time and the web: by name, a net (address, CIDR or alias), port and protocol."
  type = map(object({
    net      = string
    port     = string
    protocol = string
  }))
  default = {}
}

variable "sequence" {
  description = "Where the tenant's rules start, before the console's grants (5000)."
  type        = number
  default     = 4100
}
