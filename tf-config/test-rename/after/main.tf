# Stage 2: the same under the new name, as a rename's instance file would be. Its variables make the later stages: a
# rebuild, the image left out of the file, and the volume taken off the VM while its file stays.

moved {
  from = module.spike-old
  to   = module.spike-new
}

variable "rebuild" {
  description = "Set, it replaces the VM once, as the console's rebuild does."
  type        = string
  default     = null
}

variable "keep_image" {
  description = "False: the instance's file no longer names the image it was made from."
  type        = bool
  default     = true
}

variable "attached" {
  description = "False: the volume is off the VM, its file kept."
  type        = bool
  default     = true
}

locals {
  units = { for name, unit in { data = 1 } : name => unit if var.attached }
  paths = { for name, path in { data = vsphere_virtual_disk.spike-rename_data.vmdk_path } : name => path if var.attached }
}

module "spike-new_cloud_init" {
  source = "../../modules/cloud-init"

  hostname   = "spike-new"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys

  volumes = local.units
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
  ovf_path         = var.keep_image ? var.image_ovf : null
  dns_zone         = var.dns_zone
  dns_record       = var.dns_zone != null
  guestinfo        = module.spike-new_cloud_init.guestinfo
  enable_disk_uuid = true
  rebuild          = var.rebuild
  mac_address      = local.mac_address

  volume_units = local.units
  volume_paths = local.paths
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
}
