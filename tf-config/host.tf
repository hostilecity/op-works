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

# Shared placement for every VM; passed to modules/vm.
locals {
  vsphere_placement = {
    datacenter_id    = data.vsphere_datacenter.datacenter.id
    resource_pool_id = data.vsphere_host.default.resource_pool_id
    datastore_id     = data.vsphere_datastore.datastore.id
    host_system_id   = data.vsphere_host.default.id
  }
}
