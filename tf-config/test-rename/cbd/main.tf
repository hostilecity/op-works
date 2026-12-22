# Stage 3: as after/ once rebuilt and without its image, with create_before_destroy on the volume.

module "spike-new_cloud_init" {
  source = "../../modules/cloud-init"

  hostname   = "spike-new"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys

  volumes = { data = 1 }
}

module "spike-new" {
  source = "../../modules/vm"

  name             = "spike-new"
  placement        = module.placement.placement
  network_id       = local.network_id
  num_cpus         = 1
  memory           = 2048
  disk_gb          = 20
  disk_label       = "disk0"
  guest_id         = var.guest_id
  ovf_path         = null
  dns_zone         = var.dns_zone
  dns_record       = var.dns_zone != null
  guestinfo        = module.spike-new_cloud_init.guestinfo
  enable_disk_uuid = true
  rebuild          = "1"
  mac_address      = local.mac_address

  volume_units = { data = 1 }
  volume_paths = { data = vsphere_virtual_disk.spike-rename_data.vmdk_path }
}

output "address" {
  value = module.spike-new.ipv4
}

resource "vsphere_virtual_disk" "spike-rename_data" {
  size               = 5
  vmdk_path          = local.volume_path
  datacenter         = module.placement.volume_datacenter
  datastore          = module.placement.volume_datastore
  type               = "thin"
  create_directories = true

  lifecycle {
    create_before_destroy = true
  }
}
