# vSphere lookups shared by every project root (ADR 0010), so each root places VMs
# identically. Names match the homelab; change them here, not per project.
#
# A project's tenant (ACCESS-SEGMENTS, ADR 0021) is looked up by its port group's name, given only once the tenant's
# interface is assigned (the tenants file's interface set), so the port group exists before any root asks for it.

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
  description = "The project's tenant port group (t_<project>), once its tenant is ready; null for a project still on legacy networks."
  type        = string
  default     = null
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
  description = "The project's tenant port group, for VMs in the tenant; null until the tenant is ready."
  value       = one(data.vsphere_network.tenant[*].id)
}
