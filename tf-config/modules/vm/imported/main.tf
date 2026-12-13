# One VM that already exists and its A record, for VMs created before the console (#102). Like modules/vm, without a
# source: no ovf_deploy, clone or guestinfo, since those matter only at creation. The VM was imported without the
# laptop's OVF path, so the vSphere provider has no local file to check when the worker plans. Its resource is named
# "vm", not "this", so moving a VM here is a forget (removed) and an import.
#
# Disks are never changed through this module (review R103-1). An imported disk is labelled as vSphere names it
# ("Hard disk 1") and recorded with keep_on_remove = false, and the provider matches disks by label: a label that didn't
# match would plan the disk's deletion, VMDK included. So disk and the controller counts the import records are
# ignored, the label is vSphere's, and keep_on_remove is set, so a mistake could at most detach a disk.

terraform {
  required_providers {
    vsphere = {
      source = "hashicorp/vsphere"
    }
    cloudflare = {
      source = "cloudflare/cloudflare"
    }
  }
}

# No datacenter_id: the provider refuses it on a VM without ovf_deploy (review R103-2).
resource "vsphere_virtual_machine" "vm" {
  name             = var.name
  resource_pool_id = var.placement.resource_pool_id
  datastore_id     = var.placement.datastore_id
  host_system_id   = var.placement.host_system_id
  num_cpus         = var.num_cpus
  memory           = var.memory
  guest_id         = var.guest_id

  network_interface {
    network_id = var.network_id
  }

  disk {
    label          = "Hard disk 1"
    size           = var.disk_gb
    io_share_count = 1000
    keep_on_remove = true
  }

  lifecycle {
    # cloud-init's guestinfo, written when the VM was created, is never written back (as in modules/vm). Disks and
    # controllers are managed by hand in vSphere for these VMs (see above).
    ignore_changes = [extra_config, disk, scsi_controller_count, sata_controller_count, ide_controller_count]
  }
}

# The record's zone, by the name the instance file gives (VM-DNS-ZONE). Neither has a count: the record stays at
# cloudflare_record.this until VM-ONE-SHAPE moves every imported VM to modules/vm.
data "cloudflare_zone" "this" {
  name = var.dns_zone
}

resource "cloudflare_record" "this" {
  zone_id = data.cloudflare_zone.this.id
  name    = coalesce(var.dns_name, "${var.name}-vm")
  content = vsphere_virtual_machine.vm.default_ip_address
  type    = "A"
  ttl     = 3600
}
