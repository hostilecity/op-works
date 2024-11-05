resource "vsphere_virtual_machine" "postgres" {
  name             = "psql"
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 1024
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id     = "${data.vsphere_network.private.id}"
  }
  ovf_deploy {
    local_ovf_path = "${var.local_ovf_path}"
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
  }
}
