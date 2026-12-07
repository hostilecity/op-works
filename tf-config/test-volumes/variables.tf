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

variable "allow_unverified_ssl" {
  description = "Only for a host whose certificate this machine doesn't trust; prefer adding its CA."
  type        = bool
  default     = false
}

variable "datacenter" {
  description = "The datacenter name vsphere_virtual_disk takes: dc-01 here, as modules/placement has it (ha-datacenter on a bare ESXi host)."
  type        = string
  default     = "dc-01"
}

variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "admin_ssh_public_keys" {
  type = list(string)
}

variable "image_ovf" {
  description = "A local copy of the current image's OVA."
  type        = string
}

variable "volume_gb" {
  description = "Step 3 grows it."
  type        = number
  default     = 5
}

variable "generation" {
  description = "Step 2 changes it to replace the VM."
  type        = number
  default     = 1
}
