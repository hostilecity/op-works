# One VM and its A record. Instances call this module from their project's instance files
# (ADR 0004). New VMs are deployed from the Packer image's OVA on the worker's volume, which
# must stay there while the VM exists: the vSphere provider checks the file on every plan.
# VMs that existed before the console use modules/vm/imported, which has no source (#102).
# The clone path (template_uuid) needs vCenter, which this homelab does not have.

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
  datacenter_id    = var.placement.datacenter_id
  resource_pool_id = var.placement.resource_pool_id
  datastore_id     = var.placement.datastore_id
  host_system_id   = var.placement.host_system_id
  num_cpus         = var.num_cpus
  memory           = var.memory
  guest_id         = var.guest_id

  network_interface {
    network_id = var.network_id
  }

  # VMs deployed before the Packer image exist from an OVF. Keeping the same block keeps
  # their plan empty after the move.
  dynamic "ovf_deploy" {
    for_each = var.ovf_path == null ? [] : [var.ovf_path]
    content {
      local_ovf_path    = ovf_deploy.value
      disk_provisioning = "thin"
    }
  }

  dynamic "clone" {
    for_each = var.template_uuid == null ? [] : [var.template_uuid]
    content {
      template_uuid = clone.value
    }
  }

  disk {
    label            = "disk0"
    size             = var.disk_gb
    io_share_count   = 1000
    thin_provisioned = var.template_uuid == null ? null : true
  }

  # cloud-init reads these through VMware guestinfo (FR-0.2). Null leaves extra_config
  # unset, so existing VMs see no change. Whether guestinfo is set is not secret, but
  # Terraform marks the test as sensitive because the variable is; without nonsensitive()
  # the null result for existing VMs is marked sensitive too, and plans show an update.
  extra_config = nonsensitive(var.guestinfo == null) ? null : {
    "guestinfo.metadata"          = base64encode(var.guestinfo.metadata)
    "guestinfo.metadata.encoding" = "base64"
    "guestinfo.userdata"          = base64encode(var.guestinfo.userdata)
    "guestinfo.userdata.encoding" = "base64"
  }

  lifecycle {
    # cloud-init reads guestinfo once, on first boot, and clears the user data afterwards
    # (redact in the metadata). Ignoring later changes keeps an apply from writing it back,
    # which would also restart the VM.
    ignore_changes = [extra_config]

    precondition {
      condition     = (var.ovf_path == null) != (var.template_uuid == null)
      error_message = "Set exactly one of ovf_path (existing VMs) or template_uuid (new VMs)."
    }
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

# The record became optional for the image test boot (P3-GATES); existing VMs keep theirs at the new address.
moved {
  from = cloudflare_record.this
  to   = cloudflare_record.this[0]
}
