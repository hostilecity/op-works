# Phase 0 spike VMs (#13, #14, checked in #16). Off by default: set spike_template to the
# name of a template built by images/ to create them, and back to null to remove them.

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

data "vsphere_virtual_machine" "spike_template" {
  count         = var.spike_template == null ? 0 : 1
  name          = var.spike_template
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

module "spike" {
  source   = "./modules/vm"
  for_each = toset(var.spike_template == null ? [] : var.spike_names)

  name          = each.key
  placement     = local.vsphere_placement
  network_id    = data.vsphere_network.public.id
  num_cpus      = 1
  memory        = 2048
  disk_gb       = var.spike_disk_gb
  guest_id      = data.vsphere_virtual_machine.spike_template[0].guest_id
  template_uuid = data.vsphere_virtual_machine.spike_template[0].id
  zone_id       = var.cloudflare_zone_id

  guestinfo = {
    metadata = templatefile("${path.module}/templates/cloud-init-metadata.yaml.tftpl", { hostname = each.key })
    userdata = templatefile("${path.module}/templates/cloud-init-userdata.yaml.tftpl", merge(local.cloud_init_defaults, {
      hostname = each.key
      # Enroll only when both a release is pinned and this VM has a token.
      fleet_enroll_script_b64 = lookup(var.spike_fleet_tokens, each.key, null) == null ? "" : local.fleet_enroll_script_b64
      fleet_enroll_token_b64  = base64encode(lookup(var.spike_fleet_tokens, each.key, ""))
    }))
  }
}

output "spike-ipv4" {
  value = { for name, vm in module.spike : name => vm.ipv4 }
}
