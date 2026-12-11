variable "vsphere_server" {
  type      = string
  sensitive = true
}

variable "vsphere_user" {
  description = "The VM account (as the projects use), not op-works-net."
  type        = string
  sensitive   = true
}

variable "vsphere_password" {
  type      = string
  sensitive = true
}

variable "allow_unverified_ssl" {
  type    = bool
  default = false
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

variable "m1_network" {
  description = "Step 7: starts on Protected Network, then t_scratch1."
  type        = string
  default     = "Protected Network"

  validation {
    condition     = contains(["Protected Network", "t_scratch1"], var.m1_network)
    error_message = "m1 lives on Protected Network or t_scratch1."
  }
}
