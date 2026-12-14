# The one VM shape (VM-ONE-SHAPE, ADR 0023 point 9), with stand-in providers: neither vSphere nor Cloudflare is reached.
mock_provider "vsphere" {}

mock_provider "cloudflare" {
  mock_data "cloudflare_zone" {
    defaults = {
      id = "0123456789abcdef0123456789abcdef"
    }
  }
}

# An imported or moved VM: no source, vSphere's own disk label.
variables {
  name       = "sandbox"
  placement  = { datacenter_id = "dc", resource_pool_id = "pool", datastore_id = "ds", host_system_id = "host" }
  network_id = "network"
  num_cpus   = 1
  memory     = 2048
  disk_gb    = 20
  disk_label = "Hard disk 1"
  dns_zone   = "hostilecity.net"
}

run "imported_has_no_source" {
  command = plan

  assert {
    condition     = vsphere_virtual_machine.this.datacenter_id == null
    error_message = "Without ovf_path, datacenter_id is unset: the provider refuses it without ovf_deploy (R103-2)."
  }
  assert {
    condition     = length(vsphere_virtual_machine.this.ovf_deploy) == 0
    error_message = "Without ovf_path, there is no ovf_deploy block."
  }
  assert {
    condition     = vsphere_virtual_machine.this.disk[0].label == "Hard disk 1" && vsphere_virtual_machine.this.disk[0].size == 20
    error_message = "The disk takes the label and size the file gives."
  }
  assert {
    condition     = length(cloudflare_record.this) == 1
    error_message = "A VM gets its record by default."
  }
}

run "created_from_the_image" {
  command = plan

  variables {
    disk_label = "disk0"
    ovf_path   = "/rails/storage/images/debian13.ova"
  }

  assert {
    condition     = vsphere_virtual_machine.this.datacenter_id == "dc"
    error_message = "With ovf_path, datacenter_id is the placement's."
  }
  assert {
    condition     = vsphere_virtual_machine.this.ovf_deploy[0].local_ovf_path == "/rails/storage/images/debian13.ova"
    error_message = "With ovf_path, the VM is deployed from that OVA."
  }
  assert {
    condition     = vsphere_virtual_machine.this.disk[0].label == "disk0"
    error_message = "A created VM's disk is disk0."
  }
}

run "no_record" {
  command = plan

  variables {
    dns_record = false
    dns_zone   = null
  }

  assert {
    condition     = length(cloudflare_record.this) == 0
    error_message = "Without dns_record (the image test boot), no record."
  }
}

run "disk_label_is_one_of_two" {
  command = plan

  variables {
    disk_label = "disk1"
  }

  expect_failures = [var.disk_label]
}
