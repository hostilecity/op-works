# Phase 0 spike VMs (#13, #14, checked in #16), in the platform project. Off by default:
# set spike_template to the name of a template built by images/ to create them, and back
# to null to remove them.

variable "spike_template" {
  description = "Name of the Packer template to clone for the spike VMs. Null means no spike VMs."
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

variable "spike_fleet_tokens" {
  description = "One-time fleet-cmdb pre-registration token per spike VM name (#14). Omit a name to skip enrollment."
  type        = map(string)
  default     = {}
  sensitive   = true
}

variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

variable "fleet_agent_version" {
  type    = string
  default = null
}

variable "fleet_server_url" {
  type    = string
  default = "https://fleet-vm.hostilecity.net"
}

variable "fleet_server_ca_file" {
  type    = string
  default = "cloudflare-origin-ecc.pem"
}

data "vsphere_virtual_machine" "spike_template" {
  count         = var.spike_template == null ? 0 : 1
  name          = var.spike_template
  datacenter_id = module.placement.datacenter_id
}

module "spike_cloud_init" {
  source   = "../../modules/cloud-init"
  for_each = toset(var.spike_template == null ? [] : var.spike_names)

  hostname             = each.key
  admin_user           = var.admin_user
  ssh_keys             = var.admin_ssh_public_keys
  fleet_agent_version  = var.fleet_agent_version
  fleet_server_url     = var.fleet_server_url
  fleet_server_ca_file = var.fleet_server_ca_file
  fleet_token          = lookup(var.spike_fleet_tokens, each.key, null)
}

module "spike" {
  source   = "../../modules/vm"
  for_each = toset(var.spike_template == null ? [] : var.spike_names)

  name          = each.key
  placement     = module.placement.placement
  network_id    = module.placement.network_ids.public
  num_cpus      = 1
  memory        = 2048
  disk_gb       = var.spike_disk_gb
  guest_id      = data.vsphere_virtual_machine.spike_template[0].guest_id
  template_uuid = data.vsphere_virtual_machine.spike_template[0].id
  zone_id       = var.cloudflare_zone_id
  guestinfo     = module.spike_cloud_init[each.key].guestinfo
}

output "spike-ipv4" {
  value = { for name, vm in module.spike : name => vm.ipv4 }
}
