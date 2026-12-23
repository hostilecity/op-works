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
  description = "Record name if it is not <name>-vm: every VM requested since HOSTNAME-FIELD gives its own name (the load balancer is \"lb\")."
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

variable "enable_disk_uuid" {
  description = "Sets disk.EnableUUID, so the guest sees each disk's serial and a stable /dev/disk/by-id name (ADR 0017). True for every VM the console requests; on an existing VM, turning it on powers it off and on again. Always on while the VM has a volume."
  type        = bool
  default     = false
  nullable    = false
}

variable "volume_units" {
  description = "The instance's volumes by name, each with the SCSI target it is attached at on the first controller: 1 to 6 or 8 to 15 (7 is the controller's own; the disk's unit_number is one less from 8 on). A unit is fixed when the volume is added or attached and never changes (ADR 0017)."
  type        = map(number)
  default     = {}
  nullable    = false

  validation {
    condition     = alltrue([for name in keys(var.volume_units) : can(regex("^[a-z](?:[a-z0-9-]{0,10}[a-z0-9])?$", name))])
    error_message = "A volume's name is 1 to 12 lower case letters, digits and hyphens, starting with a letter and not ending with a hyphen: its filesystem label opw-<name> must fit ext4's 16 characters."
  }

  validation {
    condition     = alltrue([for unit in values(var.volume_units) : unit == floor(unit) && ((unit >= 1 && unit <= 6) || (unit >= 8 && unit <= 15))])
    error_message = "A volume's unit is a whole number from 1 to 6 or 8 to 15: 0 is the system disk's and 7 the SCSI controller's."
  }

  validation {
    condition     = length(distinct(values(var.volume_units))) == length(var.volume_units)
    error_message = "Two volumes can't share a unit."
  }
}

variable "volume_paths" {
  description = "Each volume's disk file by name, as its vsphere_virtual_disk's vmdk_path (volumes/<instance>/<name>.vmdk): a reference to the resource, so the file exists before the VM attaches it. The same names as volume_units."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition     = toset(keys(var.volume_paths)) == toset(keys(var.volume_units))
    error_message = "volume_paths and volume_units name the same volumes."
  }

  validation {
    condition     = alltrue([for name, path in var.volume_paths : can(regex("^volumes/[a-z][a-z0-9-]{0,61}[a-z0-9]/${name}[.]vmdk$", path))])
    error_message = "A volume's path is volumes/<instance>/<name>.vmdk, its file named as the volume."
  }
}

variable "rebuild" {
  description = "The rebuild marker (ADR 0017, VOLUME-REBUILD): the id of the console change that last rebuilt the instance, or null. Changing it replaces the VM, keeping its volumes."
  type        = string
  default     = null

  validation {
    condition     = var.rebuild == null || can(regex("^[1-9][0-9]{0,18}$", var.rebuild))
    error_message = "rebuild is a change's id: a whole number."
  }
}

variable "mac_address" {
  description = "The network card's static MAC address, assigned by the console (ADR 0017, VOLUME-REBUILD) and kept by every rebuild, or null for one ESXi generates."
  type        = string
  default     = null

  # ESXi takes a static MAC address only in 00:50:56:00:00:00 to 00:50:56:3f:ff:ff; it refuses any other, such as the
  # 00:0c:29 ones it generates, when the VM powers on.
  validation {
    condition     = var.mac_address == null || can(regex("^00:50:56:[0-3][0-9a-f]:[0-9a-f]{2}:[0-9a-f]{2}$", var.mac_address))
    error_message = "mac_address is a static MAC address in ESXi's range, 00:50:56:00:00:00 to 00:50:56:3f:ff:ff, in lowercase."
  }
}
