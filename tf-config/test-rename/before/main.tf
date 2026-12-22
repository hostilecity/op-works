# Stage 1: the VM and its volume under the old name.

module "spike-old_cloud_init" {
  source = "../../modules/cloud-init"

  hostname   = "spike-old"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys

  volumes = { data = 1 }
}

module "spike-old" {
  source = "../../modules/vm"

  name             = "spike-old"
  placement        = module.placement.placement
  network_id       = local.network_id
  num_cpus         = 1
  memory           = 2048
  disk_gb          = 20
  disk_label       = "disk0"
  guest_id         = var.guest_id
  ovf_path         = var.image_ovf
  dns_zone         = var.dns_zone
  dns_record       = var.dns_zone != null
  guestinfo        = module.spike-old_cloud_init.guestinfo
  enable_disk_uuid = true
  rebuild          = null
  mac_address      = local.mac_address

  volume_units = { data = 1 }
  volume_paths = { data = vsphere_virtual_disk.spike-rename_data.vmdk_path }
}

output "address" {
  value = module.spike-old.ipv4
}

resource "vsphere_virtual_disk" "spike-rename_data" {
  size               = 5
  vmdk_path          = local.volume_path
  datacenter         = module.placement.volume_datacenter
  datastore          = module.placement.volume_datastore
  type               = "thin"
  create_directories = true
}
