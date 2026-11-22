# Phase 0 spike VM (#13, #14, checked in #16). Off by default: set spike_template to the
# name of a template built by images/ to create it, and back to null to remove it.

variable "spike_template" {
  description = "Name of the Packer template to clone for the spike VM. Null means no spike VM."
  type        = string
  default     = null
}

variable "spike_disk_gb" {
  description = "Larger than the template's 10 GB, to prove the root filesystem grows (AC-0.1)."
  type        = number
  default     = 60
}

data "vsphere_virtual_machine" "spike_template" {
  count         = var.spike_template == null ? 0 : 1
  name          = var.spike_template
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

module "spike" {
  source = "./modules/vm"
  count  = var.spike_template == null ? 0 : 1

  name          = "spike-01"
  placement     = local.vsphere_placement
  network_id    = data.vsphere_network.public.id
  num_cpus      = 1
  memory        = 2048
  disk_gb       = var.spike_disk_gb
  guest_id      = data.vsphere_virtual_machine.spike_template[0].guest_id
  template_uuid = data.vsphere_virtual_machine.spike_template[0].id
  zone_id       = var.cloudflare_zone_id

  guestinfo = {
    metadata = templatefile("${path.module}/templates/cloud-init-metadata.yaml.tftpl", { hostname = "spike-01" })
    userdata = templatefile("${path.module}/templates/cloud-init-userdata.yaml.tftpl", merge(local.cloud_init_defaults, { hostname = "spike-01" }))
  }
}

output "spike-ipv4" {
  value = one(module.spike[*].ipv4)
}
