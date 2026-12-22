# Stage 4: the volume's resource and its disk on the VM both gone from the file, as a delete leaves it.

variable "keep_image" {
  type    = bool
  default = false
}

module "spike-new_cloud_init" {
  source = "../../modules/cloud-init"

  hostname   = "spike-new"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys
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
  rebuild          = "1"
  mac_address      = local.mac_address
}

output "address" {
  value = module.spike-new.ipv4
}
