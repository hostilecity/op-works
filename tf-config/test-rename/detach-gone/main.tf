# As detach/ once data is detached, with data's own resource gone too: as a Delete would leave the files.

module "spike-new_cloud_init" {
  source = "../../modules/cloud-init"

  hostname   = "spike-new"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys

  volumes = { keep = 2 }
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
  ovf_path         = var.image_ovf
  dns_zone         = null
  dns_record       = false
  guestinfo        = module.spike-new_cloud_init.guestinfo
  enable_disk_uuid = true
  rebuild          = null
  mac_address      = local.mac_address

  volume_units = { keep = 2 }
  volume_paths = { keep = vsphere_virtual_disk.spike-rename_keep.vmdk_path }
}

output "address" {
  value = module.spike-new.ipv4
}

resource "vsphere_virtual_disk" "spike-rename_keep" {
  size               = 5
  vmdk_path          = "volumes/spike-rename/keep.vmdk"
  datacenter         = module.placement.volume_datacenter
  datastore          = module.placement.volume_datastore
  type               = "thin"
  create_directories = false # as in detach/: a change of it would make the disk again
}
