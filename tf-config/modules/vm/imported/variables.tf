variable "name" {
  description = "VM name in vSphere. Also the hostname, and the DNS name unless dns_name is set."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,61}[a-z0-9]$", var.name))
    error_message = "name must be a valid hostname label: lower case letters, digits and hyphens."
  }
}

variable "placement" {
  description = "Where the VM runs: local.vsphere_placement in host.tf."
  type = object({
    datacenter_id    = string
    resource_pool_id = string
    datastore_id     = string
    host_system_id   = string
  })
}

variable "network_id" {
  description = "vSphere network id, for example data.vsphere_network.public.id."
  type        = string
}

variable "num_cpus" {
  type = number
}

variable "memory" {
  description = "Memory in MB."
  type        = number
}

variable "disk_gb" {
  description = "Disk size in GB. vSphere can grow a disk but not shrink it."
  type        = number
}

variable "guest_id" {
  description = "vSphere guest OS id. This ESXi accepts debian11_64Guest (used for Debian 13 too) but not debian12_64Guest."
  type        = string
  default     = "debian11_64Guest"
}

variable "dns_zone" {
  description = "The Cloudflare zone of the A record, by name (as hostilecity.net)."
  type        = string
  nullable    = false
}

variable "dns_name" {
  description = "Record name if it is not <name>-vm (the load balancer is \"lb\")."
  type        = string
  default     = null
}

variable "fleet_agent" {
  description = "Provisioned with the fleet agent (FR-1.3, ADR 0008). A record for the console, which reads it from the plan; enrollment itself is the cloud-init module's fleet_token, used only at creation. Keep it a literal true or false."
  type        = bool
  default     = false
  nullable    = false
}
