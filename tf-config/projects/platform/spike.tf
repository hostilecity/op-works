# Phase 0 spike VMs (#13, #14, checked in #16), in the platform project. Off by default:
# set spike_image_ovf to the Packer image's OVA to create them, and back to null
# to remove them.

variable "spike_image_ovf" {
  description = "Absolute path to the Packer image (images/output/<version>/<version>.ova). Null means no spike VMs."
  type        = string
  default     = null
}

variable "spike_names" {
  description = "Spike VMs to create. Two prove that clones get different machine IDs (AC-0.2)."
  type        = list(string)
  default     = ["spike-01"]
}

variable "spike_disk_gb" {
  description = "Larger than the template's 10 GB, to prove the root filesystem grows (AC-0.1)."
  type        = number
  default     = 60
}

module "spike_cloud_init" {
  source   = "../../modules/cloud-init"
  for_each = toset(var.spike_image_ovf == null ? [] : var.spike_names)

  hostname   = each.key
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys
}

module "spike" {
  source   = "../../modules/vm"
  for_each = toset(var.spike_image_ovf == null ? [] : var.spike_names)

  name       = each.key
  placement  = module.placement.placement
  network_id = module.placement.network_ids.public
  num_cpus   = 1
  memory     = 2048
  disk_gb    = var.spike_disk_gb
  disk_label = "disk0"
  guest_id   = "debian11_64Guest"
  ovf_path   = var.spike_image_ovf
  dns_zone   = "hostilecity.net"
  guestinfo  = module.spike_cloud_init[each.key].guestinfo
}

output "spike-ipv4" {
  value = { for name, vm in module.spike : name => vm.ipv4 }
}
