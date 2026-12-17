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

variable "disk_label" {
  description = "The disk's label as the VM's state holds it: \"disk0\" for a VM created from ovf_path, \"Hard disk 1\" for an imported one. The provider matches disks by label: any other value plans the disk's deletion."
  type        = string

  validation {
    condition     = contains(["disk0", "Hard disk 1"], var.disk_label)
    error_message = "disk_label is \"disk0\" (a VM created from ovf_path) or \"Hard disk 1\" (an imported VM), as its state holds it."
  }
}

variable "guest_id" {
  description = "vSphere guest OS id. This ESXi accepts debian11_64Guest (used for Debian 13 too) but not debian12_64Guest."
  type        = string
  default     = "debian11_64Guest"
}

variable "ovf_path" {
  description = "The Packer image's OVA a new VM is deployed from. Used only at creation, then ignored; null for an imported or moved VM."
  type        = string
  default     = null
}

variable "guestinfo" {
  description = "cloud-init metadata and user data, passed through VMware guestinfo, read once at creation. Null for an imported or moved VM."
  type = object({
    metadata = string
    userdata = string
  })
  default   = null
  sensitive = true
}

variable "dns_zone" {
  description = "The Cloudflare zone of the A record, by name (as hostilecity.net). Null only without the record (dns_record false)."
  type        = string

  validation {
    condition     = var.dns_zone != null || !var.dns_record
    error_message = "dns_zone names the record's zone, as hostilecity.net: it may be null only when dns_record is false."
  }
}

variable "dns_name" {
  description = "Record name if it is not <name>-vm (the load balancer is \"lb\")."
  type        = string
  default     = null
}

variable "fleet_agent" {
  description = "Unused since FLEET-AGENT-SERVICE: whether a VM has the fleet agent is whether its services file lists fleet_agent. Kept only so instance files written before still validate; the console no longer writes or reads it. Drop it once no instance file sets it."
  type        = bool
  default     = false
  nullable    = false
}

variable "dns_record" {
  description = "Whether the VM gets its A record. False only for the image test boot's throwaway VM (P3-GATES)."
  type        = bool
  default     = true
  nullable    = false
}
