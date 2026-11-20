# resource "vsphere_virtual_machine" "database" {
#   name             = "db"
#   datacenter_id    = data.vsphere_datacenter.datacenter.id
#   resource_pool_id = data.vsphere_host.default.resource_pool_id
#   datastore_id     = data.vsphere_datastore.datastore.id
#   host_system_id   = data.vsphere_host.default.id
#   num_cpus         = 1
#   memory           = 1024
#   guest_id         = "debian11_64Guest"
#   network_interface {
#     network_id     = "${data.vsphere_network.private.id}"
#   }
#   ovf_deploy {
#     local_ovf_path = "${var.local_ovf_path}"
#     disk_provisioning = "thin"
#   }
#   disk {
#     label          = "disk0"
#     size           = 20
#     io_share_count = 1000
#   }
# }
#
# resource "vsphere_virtual_machine" "application" {
#   count            = 3
#   name             = "app${count.index}"
#   datacenter_id    = data.vsphere_datacenter.datacenter.id
#   resource_pool_id = data.vsphere_host.default.resource_pool_id
#   datastore_id     = data.vsphere_datastore.datastore.id
#   host_system_id   = data.vsphere_host.default.id
#   num_cpus         = 1
#   memory           = 2048
#   guest_id         = "debian11_64Guest"
#   network_interface {
#     network_id     = "${data.vsphere_network.protected.id}"
#   }
#   ovf_deploy {
#     local_ovf_path = "${var.local_ovf_path}"
#     disk_provisioning = "thin"
#   }
#   disk {
#     label          = "disk0"
#     size           = 20
#     io_share_count = 1000
#   }
# }

resource "vsphere_virtual_machine" "security" {
  name             = "security"
  datacenter_id    = data.vsphere_datacenter.datacenter.id
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 2048
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id = data.vsphere_network.public.id
  }
  ovf_deploy {
    local_ovf_path    = var.local_ovf_path
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
    io_share_count = 1000
  }
}

resource "vsphere_virtual_machine" "fleet" {
  name             = "fleet"
  datacenter_id    = data.vsphere_datacenter.datacenter.id
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 2048
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id = data.vsphere_network.public.id
  }
  ovf_deploy {
    local_ovf_path    = var.local_ovf_path
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
    io_share_count = 1000
  }
}

resource "vsphere_virtual_machine" "sandbox" {
  name             = "sandbox"
  datacenter_id    = data.vsphere_datacenter.datacenter.id
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 2048
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id = data.vsphere_network.public.id
  }
  ovf_deploy {
    local_ovf_path    = var.local_ovf_path
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
    io_share_count = 1000
  }
}

resource "vsphere_virtual_machine" "shadetree" {
  name             = "shadetree"
  datacenter_id    = data.vsphere_datacenter.datacenter.id
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 2048
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id = data.vsphere_network.public.id
  }
  ovf_deploy {
    local_ovf_path    = var.local_ovf_path
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
    io_share_count = 1000
  }
}

resource "vsphere_virtual_machine" "shadetree-app0" {
  name             = "shadetree-app0"
  datacenter_id    = data.vsphere_datacenter.datacenter.id
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 2048
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id = data.vsphere_network.public.id
  }
  ovf_deploy {
    local_ovf_path    = var.local_ovf_path
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
    io_share_count = 1000
  }
}

resource "vsphere_virtual_machine" "shadetree-staging-app0" {
  name             = "shadetree-staging-app0"
  datacenter_id    = data.vsphere_datacenter.datacenter.id
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 2048
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id = data.vsphere_network.public.id
  }
  ovf_deploy {
    local_ovf_path    = var.local_ovf_path
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
    io_share_count = 1000
  }
}

resource "vsphere_virtual_machine" "loadbalancer" {
  name             = "lb"
  datacenter_id    = data.vsphere_datacenter.datacenter.id
  resource_pool_id = data.vsphere_host.default.resource_pool_id
  datastore_id     = data.vsphere_datastore.datastore.id
  host_system_id   = data.vsphere_host.default.id
  num_cpus         = 1
  memory           = 1024
  guest_id         = "debian11_64Guest"
  network_interface {
    network_id = data.vsphere_network.protected.id
  }
  ovf_deploy {
    local_ovf_path    = var.local_ovf_path
    disk_provisioning = "thin"
  }
  disk {
    label          = "disk0"
    size           = 20
    io_share_count = 1000
  }
}

output "loadbalancer-ipv4" {
  value = vsphere_virtual_machine.loadbalancer.default_ip_address
}

output "security-ipv4" {
  value = vsphere_virtual_machine.security.default_ip_address
}

output "fleet-ipv4" {
  value = vsphere_virtual_machine.fleet.default_ip_address
}

output "sandbox-ipv4" {
  value = vsphere_virtual_machine.sandbox.default_ip_address
}

output "shadetree-ipv4" {
  value = vsphere_virtual_machine.shadetree.default_ip_address
}

output "shadetree-app0-ipv4" {
  value = vsphere_virtual_machine.shadetree-app0.default_ip_address
}

output "shadetree-staging-app0-ipv4" {
  value = vsphere_virtual_machine.shadetree-staging-app0.default_ip_address
}

# output "database-ipv4" {
#   value = vsphere_virtual_machine.database.default_ip_address
# }
#
# output "application-ipv4" {
#   value = ["${vsphere_virtual_machine.application.*.default_ip_address}"]
# }