# One VM and its A record, for every VM (VM-ONE-SHAPE, ADR 0023 point 9, ADR 0004): one the console created from the
# Packer image's OVA, one created before the console and imported (#102), and one moved in from another root. Instances
# call it from their root's instance files. Terraform manages CPU, memory and disk growth the same way for each.
#
# - ovf_deploy and datacenter_id are used only at creation, then ignored. Every ovf_deploy field is ForceNew, so
#   without the ignore a later edit of ovf_path would replace the VM, and the provider refuses datacenter_id without
#   ovf_deploy (review R103-2). While a VM's configuration has ovf_deploy, the provider checks on every plan that the
#   local OVA exists: a created VM's file keeps its ovf_path, so its OVA stays on the worker while the VM exists. Spike
#   step 6 (#239) found that dropping ovf_path stops that check; the file keeps it until a no-change plan without it is
#   recorded. Imported and moved VMs have no ovf_path, so the provider has no local file to check when the worker plans.
# - The disk is matched by label. The provider keys disks on it, so a label that didn't match state would plan the
#   disk's deletion, VMDK included (review R103-1; spike step 5): a created VM's disk is "disk0", and an imported or
#   moved one's is vSphere's own "Hard disk 1", whatever the configuration says (spike step 7). The caller passes the
#   label state holds; it is never guessed. keep_on_remove is unset (false), as both kinds' states hold. The console's
#   disk check refuses any plan that changes a disk beyond growing it (Runs::TerraformPlan#disk_refusals), since the
#   provider doesn't stop a relabel.
# - Controllers are never managed through Terraform here: the import records their counts, all four ignored.
# - The clone path (template_uuid) went: it needs vCenter, which this homelab doesn't have.
# - The two moved blocks map modules/vm/imported's addresses (gone with VM-ONE-SHAPE) here. A moved block whose from
#   isn't in state does nothing; they stay, so a state restored from an older backup still converts.

terraform {
  required_providers {
    vsphere = {
      source = "hashicorp/vsphere"
    }
    cloudflare = {
      # As every root has it; the module's own terraform test needs it too (VM-DNS-ZONE).
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
  }
}

resource "vsphere_virtual_machine" "this" {
  name             = var.name
  datacenter_id    = var.ovf_path == null ? null : var.placement.datacenter_id
  resource_pool_id = var.placement.resource_pool_id
  datastore_id     = var.placement.datastore_id
  host_system_id   = var.placement.host_system_id
  num_cpus         = var.num_cpus
  memory           = var.memory
  guest_id         = var.guest_id

  network_interface {
    network_id = var.network_id
  }

  # Only at creation: ignored afterwards (below).
  dynamic "ovf_deploy" {
    for_each = var.ovf_path == null ? [] : [var.ovf_path]
    content {
      local_ovf_path    = ovf_deploy.value
      disk_provisioning = "thin"
    }
  }

  disk {
    label          = var.disk_label
    size           = var.disk_gb
    io_share_count = 1000
  }

  # cloud-init reads these through VMware guestinfo (FR-0.2). Null for a VM that wasn't created here. Whether guestinfo is
  # set is not secret, but Terraform marks the test as sensitive because the variable is; without nonsensitive() the
  # null result is marked sensitive too, and plans show an update.
  extra_config = nonsensitive(var.guestinfo == null) ? null : {
    "guestinfo.metadata"          = base64encode(var.guestinfo.metadata)
    "guestinfo.metadata.encoding" = "base64"
    "guestinfo.userdata"          = base64encode(var.guestinfo.userdata)
    "guestinfo.userdata.encoding" = "base64"
  }

  lifecycle {
    # extra_config: cloud-init reads guestinfo once and clears the user data, and writing it back would restart the VM.
    # ovf_deploy and datacenter_id: creation only (above). The controller counts: as the import records them.
    ignore_changes = [extra_config, ovf_deploy, datacenter_id, scsi_controller_count, sata_controller_count, ide_controller_count, nvme_controller_count]
  }
}

# The record's zone, looked up by the name the instance file gives (VM-DNS-ZONE, ADR 0023 point 6): the token needs Zone
# Read for it, which the console's Cloudflare check proves. None without the record.
data "cloudflare_zone" "this" {
  count = var.dns_record ? 1 : 0

  name = var.dns_zone
}

resource "cloudflare_record" "this" {
  count = var.dns_record ? 1 : 0

  zone_id = data.cloudflare_zone.this[0].id
  name    = coalesce(var.dns_name, "${var.name}-vm")
  content = vsphere_virtual_machine.this.default_ip_address
  type    = "A"
  ttl     = 3600
}

# modules/vm/imported's VM address.
moved {
  from = vsphere_virtual_machine.vm
  to   = vsphere_virtual_machine.this
}

# The record became optional for the image test boot (P3-GATES); modules/vm/imported's record had no count either.
moved {
  from = cloudflare_record.this
  to   = cloudflare_record.this[0]
}
