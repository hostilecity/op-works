variable "vsphere_server" {
  type      = string
  sensitive = true
}

variable "vsphere_user" {
  description = "op-works-net, the account with only Host.Config.Network. Not the VM account."
  type        = string
  sensitive   = true
}

variable "vsphere_password" {
  type      = string
  sensitive = true
}

variable "allow_unverified_ssl" {
  description = "Only for a host whose certificate this machine doesn't trust; prefer adding its CA."
  type        = bool
  default     = false
}

variable "virtual_switch" {
  description = "The vSwitch whose uplink reaches OPNsense's parent interface for tenants: vSwitch0 (vmnic0 to igb1)."
  type        = string
  default     = "vSwitch0"
}

variable "tenants" {
  description = "Scratch port group name to VLAN ID. Names start t_, as Terraform will only ever manage port groups named so."
  type        = map(number)
  default     = { t_scratch1 = 2701, t_scratch2 = 2702 } # the protected tenant range, 2701-2799, allowed on the switch

  validation {
    condition     = alltrue([for name, id in var.tenants : startswith(name, "t_") && id >= 2 && id <= 4094])
    error_message = "Port groups start t_ and VLAN IDs are 2 to 4094."
  }
}
