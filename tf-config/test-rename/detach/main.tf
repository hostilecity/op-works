# The detach steps (docs/runbooks/volume-detach-spike.md): one VM made from the image with two volumes, "data" at unit 1
# and "keep" behind it at unit 2. With attached=false, as a Detach would leave the file: data's own resource stays, and
# the VM's module no longer names it.

variable "attached" {
  description = "False: data is off the VM, its file kept."
  type        = bool
  default     = true
}

variable "data_unit" {
  description = "Attached again, data goes behind keep. Ahead of it, Terraform would change keep's disk: it matches the disks of a VM made from an image by position."
  type        = number
  default     = 1
}

locals {
  units = { for name, unit in { data = var.data_unit, keep = 2 } : name => unit if name != "data" || var.attached }
  paths = { for name, path in {
    data = vsphere_virtual_disk.spike-rename_data.vmdk_path
    keep = vsphere_virtual_disk.spike-rename_keep.vmdk_path
  } : name => path if name != "data" || var.attached }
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
  ovf_path         = var.image_ovf
  dns_zone         = null
  dns_record       = false
  guestinfo        = module.spike-new_cloud_init.guestinfo
  enable_disk_uuid = true
  rebuild          = null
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

resource "vsphere_virtual_disk" "spike-rename_keep" {
  size               = 5
  vmdk_path          = "volumes/spike-rename/keep.vmdk"
  datacenter         = module.placement.volume_datacenter
  datastore          = module.placement.volume_datastore
  type               = "thin"
  create_directories = false

  # data's makes the folder they share. The provider (2.12.0) fails when it is there already: it looks for "already
  # exists" at the start of the host's answer, which starts with "ServerFaultCode:".
  depends_on = [vsphere_virtual_disk.spike-rename_data]
}
