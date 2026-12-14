# VM-ONE-SHAPE's candidate modules/vm (#239, ADR 0023 point 9), used only by the spike roots beside it
# (docs/runbooks/vm-one-shape-spike.md). If the spike passes, this becomes tf-config/modules/vm and modules/vm/imported
# goes; until then nothing outside tf-config/test-shapes/ calls it.
#
# One VM and its A record, for every VM: one the console created from the Packer image's OVA, one imported in #102 and
# one moved in from another root. Terraform manages CPU, memory and disk growth the same way for each.
#
# - ovf_deploy and datacenter_id are used only at creation, then ignored. Every ovf_deploy field is ForceNew, so
#   without the ignore a later edit of ovf_path would replace the VM, and the provider refuses datacenter_id without
#   ovf_deploy (review R103-2). While a VM's state holds ovf_deploy, the provider checks on every plan that the local
#   OVA exists, and skips its own disk diff checks (shrink, duplicate label). Imported and moved VMs have neither.
# - The disk is matched by label. The provider keys disks on it, so a label that didn't match state would plan the
#   disk's deletion, VMDK included (review R103-1): a created VM's disk is "disk0", an imported one's is vSphere's
#   "Hard disk 1". The caller passes the label state holds; it is never guessed. keep_on_remove is unset (false), as
#   both shapes' states hold.
# - Controllers are never managed through Terraform here: the import records their counts, all four ignored.
# - The two moved blocks map modules/vm/imported's addresses here; a moved block whose from isn't in state does nothing.

terraform {
  required_providers {
    vsphere = {
      source = "hashicorp/vsphere"
    }
    cloudflare = {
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

  # cloud-init reads these through VMware guestinfo (FR-0.2), as in modules/vm. Null for a VM that wasn't created here.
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

# The record's zone, looked up by the name the instance file gives (VM-DNS-ZONE). None without the record.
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
