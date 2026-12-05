# One VM that already exists and its A record, for VMs created before the console (#102). Like modules/vm, without a
# source: no ovf_deploy, clone or guestinfo, since those matter only at creation. The VM was imported without the
# laptop's OVF path, so the vSphere provider has no local file to check when the worker plans. Its resource is named
# "vm", not "this", so moving a VM here is a forget (removed) and an import, never a replacement.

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

resource "vsphere_virtual_machine" "vm" {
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

  disk {
    label          = "disk0"
    size           = var.disk_gb
    io_share_count = 1000
  }

  lifecycle {
    # cloud-init's guestinfo, written when the VM was created, is never written back (as in modules/vm).
    ignore_changes = [extra_config]
  }
}

resource "cloudflare_record" "this" {
  zone_id = var.zone_id
  name    = coalesce(var.dns_name, "${var.name}-vm")
  content = vsphere_virtual_machine.vm.default_ip_address
  type    = "A"
  ttl     = 3600
}
