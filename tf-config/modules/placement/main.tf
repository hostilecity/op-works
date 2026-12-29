# vSphere lookups shared by every project root (ADR 0010), so each root places VMs
# identically. Names match the homelab; change them here, not per project.
#
# A new tenant's root (TENANT-CREATE, ADR 0023) looks its tenant's port group up by name, given only once the tenant's
# interface is assigned (the tenants file's interface set), so the port group exists before any root asks for it.
# Legacy roots pass none since TENANT-CREATE's hand edit (ADR 0023 point 1).

terraform {
  required_providers {
    vsphere = {
      source = "hashicorp/vsphere"
    }
  }
}

data "vsphere_datacenter" "datacenter" {
  name = "dc-01"
}

data "vsphere_host" "default" {
  name          = "rack.hostilecity.local"
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

data "vsphere_datastore" "datastore" {
  name          = "datastore1"
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

data "vsphere_network" "public" {
  name          = "Public Network"
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

data "vsphere_network" "protected" {
  name          = "Protected Network"
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

data "vsphere_network" "private" {
  name          = "Private Network"
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

variable "tenant_port_group" {
  description = "The tenant's port group (t_<name>), once its interface is assigned; null for a legacy root, whose VMs are on the legacy networks."
  type        = string
  default     = null
}

variable "rail_port_groups" {
  description = "The port group of each of the tenant's rails (ADR 0026) by its posture, null until its interface is assigned; none for a tenant without rails of its own."
  type        = map(string)
  default     = {}
}

data "vsphere_network" "rails" {
  for_each = { for posture, name in var.rail_port_groups : posture => name if name != null }

  name          = each.value
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

data "vsphere_network" "tenant" {
  count = var.tenant_port_group == null ? 0 : 1

  name          = var.tenant_port_group
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

output "placement" {
  description = "Pass to modules/vm's placement input."
  value = {
    datacenter_id    = data.vsphere_datacenter.datacenter.id
    resource_pool_id = data.vsphere_host.default.resource_pool_id
    datastore_id     = data.vsphere_datastore.datastore.id
    host_system_id   = data.vsphere_host.default.id
  }
}

output "datacenter_id" {
  value = data.vsphere_datacenter.datacenter.id
}

output "network_ids" {
  value = {
    public    = data.vsphere_network.public.id
    protected = data.vsphere_network.protected.id
    private   = data.vsphere_network.private.id
  }
}

output "tenant_network_id" {
  description = "The tenant's port group, for VMs in the tenant; null until its interface is assigned, and in a legacy root."
  value       = one(data.vsphere_network.tenant[*].id)
}

output "rail_network_ids" {
  description = "Each rail's port group by its posture, for an instance on it; null for one that isn't ready."
  value       = { for posture in ["public", "protected", "private"] : posture => try(data.vsphere_network.rails[posture].id, null) }
}

# Where a volume's own disk file lives (ADR 0017): vsphere_virtual_disk takes the datacenter and datastore by name.
output "volume_datacenter" {
  value = data.vsphere_datacenter.datacenter.name
}

output "volume_datastore" {
  value = data.vsphere_datastore.datastore.name
}
