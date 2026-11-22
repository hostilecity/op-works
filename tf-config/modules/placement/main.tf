# vSphere lookups shared by every project root (ADR 0010), so each root places VMs
# identically. Names match the homelab; change them here, not per project.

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
