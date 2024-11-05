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
