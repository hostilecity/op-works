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
# - The record's address is the VM's own, never a Docker bridge's (VM-GUEST-ADDRESS, 2026-12-16): below.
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

  # A console-assigned static MAC address (owner, 2026-12-21), from ESXi's static range 00:50:56:00:00:00 to
  # 00:50:56:3f:ff:ff: a new instance gets one at creation and an existing one at its first rebuild, and every rebuild
  # keeps it. Without it, ESXi generates one (use_static_mac false and mac_address unset, as every instance had before),
  # and the plan is unchanged.
  network_interface {
    network_id     = var.network_id
    use_static_mac = var.mac_address != null
    mac_address    = var.mac_address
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

  # The instance's volumes (ADR 0017, VOLUME-DISKS): each its own vsphere_virtual_disk, declared with prevent_destroy in
  # the instance file, attached here at the SCSI unit the file fixes for it, in unit order. Replacing or destroying the
  # VM detaches the file and leaves it on the datastore (VOLUMES-SPIKE, #142). io_share_count is set, as on the system
  # disk: left out, every plan would change it to 0 (spike quirk 3).
  # A volume's unit, here and everywhere in the console, is its SCSI target on the first controller: 1 to 6 or 8 to 15,
  # as the guest sees it (opw-volume.sh finds it there). The provider's unit_number skips the controller's own target 7
  # (assignDisk: target = unit_number % 15, plus one from 7 on), so targets 8 to 15 are unit_numbers 7 to 14.
  dynamic "disk" {
    for_each = local.volumes_by_unit
    content {
      label          = "volume-${disk.value}"
      attach         = true
      path           = var.volume_paths[disk.value]
      datastore_id   = var.placement.datastore_id
      unit_number    = var.volume_units[disk.value] > 7 ? var.volume_units[disk.value] - 1 : var.volume_units[disk.value]
      io_share_count = 1000
    }
  }

  # disk.EnableUUID, so the guest sees each disk's serial and a stable /dev/disk/by-id name. Set as the attribute: in
  # extra_config alone, every later plan would set it back to null (spike quirk 2). Always on with a volume; turning it
  # on powers the VM off and on again (TerraformPlan#power_off?).
  enable_disk_uuid = var.enable_disk_uuid || length(var.volume_units) > 0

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
    # A rebuild (ADR 0017, VOLUME-REBUILD): a new marker replaces the VM, and only the VM. Its volumes are detached and
    # attached again at the same units (VOLUMES-SPIKE, #142); its system disk is made again from the image.
    replace_triggered_by = [terraform_data.rebuild]
    # extra_config: cloud-init reads guestinfo once and clears the user data, and writing it back would restart the VM.
    # ovf_deploy and datacenter_id: creation only (above). The controller counts: as the import records them.
    ignore_changes = [extra_config, ovf_deploy, datacenter_id, scsi_controller_count, sata_controller_count, ide_controller_count, nvme_controller_count]
  }
}

# The rebuild marker (ADR 0017, VOLUME-REBUILD): the instance file's rebuild, the id of the change that last rebuilt it,
# or null. A change of it is an update of this resource, which replace_triggered_by turns into a replace of the VM.
# Creating it, as the first plan after this was added does for every VM, triggers nothing: only an update or a replace
# of a referenced resource does.
resource "terraform_data" "rebuild" {
  input = var.rebuild
}

# The VM's address (VM-GUEST-ADDRESS): the provider's default_ip_address when it can be the VM's own, else the first of
# guest_ip_addresses that can. VMware Tools reports a guest's Docker bridges too (Kamal's kamal network, docker0), and
# the provider picks the first address on the default gateway's subnet or, when the guest reports no gateway (as just
# after a network card moves), the first it lists, which can be a bridge's: moving shadetree into its tenant
# (2026-12-16) picked 172.18.0.1, and the record would have pointed there. Ignored: IPv6 (the record is an A record),
# 172.16.0.0/12 (Docker's default address pools: no homelab network uses it, and its kamal networks are 172.30.x),
# link-local and loopback. The provider's ignored_guest_ips doesn't help: hashicorp/vsphere 2.12.0 applies it only to
# its create and power-on waiters, never to choosing default_ip_address. Null when the guest reports no such address.
locals {
  # The volumes' names by their unit, zero-padded so the dynamic disk block lists them in unit order.
  volumes_by_unit = { for name, unit in var.volume_units : format("%02d", unit) => name }

  docker_or_local = "^(?:172[.](?:1[6-9]|2[0-9]|3[01])|169[.]254|127)[.]"

  guest_addresses = vsphere_virtual_machine.this.guest_ip_addresses == null ? [] : vsphere_virtual_machine.this.guest_ip_addresses

  guest_ipv4 = [
    for ip in concat([vsphere_virtual_machine.this.default_ip_address], local.guest_addresses) : ip
    if can(regex("^[0-9]{1,3}(?:[.][0-9]{1,3}){3}$", ip)) && !can(regex(local.docker_or_local, ip))
  ]

  ipv4 = length(local.guest_ipv4) > 0 ? local.guest_ipv4[0] : null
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
  content = local.ipv4
  type    = "A"
  ttl     = 300 # OPNsense follows an instance by its name (DNS-TTL)

  lifecycle {
    # Never a record without the VM's own address (VM-GUEST-ADDRESS): a guest reporting only Docker bridges, or none,
    # stops the plan here. Unknown until a new VM is created, which defers the check to apply.
    precondition {
      condition     = local.ipv4 != null
      error_message = "${var.name}'s guest tools report no address that can be its own (only Docker bridges, link-local or none): start the VM or wait for its network, then plan again."
    }
  }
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
