# Volumes (ADR 0017, VOLUME-DISKS), as the volumes spike found the provider needs them (#142), with stand-in
# providers: neither vSphere nor Cloudflare is reached.
mock_provider "vsphere" {}

mock_provider "cloudflare" {
  mock_data "cloudflare_zone" {
    defaults = {
      id = "0123456789abcdef0123456789abcdef"
    }
  }
}

variables {
  name       = "web"
  placement  = { datacenter_id = "dc", resource_pool_id = "pool", datastore_id = "ds", host_system_id = "host" }
  network_id = "network"
  num_cpus   = 1
  memory     = 2048
  disk_gb    = 20
  disk_label = "disk0"
  dns_zone   = "example.net"
}

run "no_volumes_no_uuid" {
  command = plan

  assert {
    condition     = length(vsphere_virtual_machine.this.disk) == 1
    error_message = "Without volumes, the system disk alone."
  }
  assert {
    condition     = vsphere_virtual_machine.this.enable_disk_uuid == false
    error_message = "An existing VM keeps disk.EnableUUID off until asked: turning it on powers it off."
  }
}

run "uuid_when_asked" {
  command = plan

  variables {
    enable_disk_uuid = true
  }

  assert {
    condition     = vsphere_virtual_machine.this.enable_disk_uuid == true
    error_message = "enable_disk_uuid sets the attribute (spike quirk 2)."
  }
}

run "volumes_attach_in_unit_order" {
  command = plan

  variables {
    volume_units = { uploads = 10, data = 2, logs = 1 }
    volume_paths = { uploads = "volumes/web/uploads.vmdk", data = "volumes/old-web/data.vmdk", logs = "volumes/web/logs.vmdk" }
  }

  assert {
    condition     = [for d in vsphere_virtual_machine.this.disk : d.label] == ["disk0", "volume-logs", "volume-data", "volume-uploads"]
    error_message = "The system disk first, then each volume in unit order, labelled volume-<name>."
  }
  assert {
    condition     = [for d in slice(vsphere_virtual_machine.this.disk, 1, 4) : d.unit_number] == [1, 2, 9]
    error_message = "Each volume at the SCSI target the file fixes for it: target 10 is the provider's unit_number 9."
  }
  assert {
    condition     = alltrue([for d in slice(vsphere_virtual_machine.this.disk, 1, 4) : d.attach && d.io_share_count == 1000 && d.datastore_id == "ds"])
    error_message = "Each volume is attached, not created, with io_share_count set (spike quirk 3), on the placement's datastore."
  }
  assert {
    condition     = vsphere_virtual_machine.this.disk[2].path == "volumes/old-web/data.vmdk"
    error_message = "A volume attached from another instance keeps its own file."
  }
  assert {
    condition     = vsphere_virtual_machine.this.enable_disk_uuid == true
    error_message = "A VM with a volume always has disk.EnableUUID."
  }
}

run "targets_past_the_controller" {
  command = plan

  variables {
    volume_units = { low = 6, first = 8, last = 15 }
    volume_paths = { low = "volumes/web/low.vmdk", first = "volumes/web/first.vmdk", last = "volumes/web/last.vmdk" }
  }

  assert {
    condition     = [for d in slice(vsphere_virtual_machine.this.disk, 1, 4) : d.unit_number] == [6, 7, 14]
    error_message = "The provider skips target 7 (assignDisk): target 6 is unit_number 6, target 8 is 7 and target 15 is 14, all on the first controller."
  }
}

run "refuses_a_long_name" {
  command = plan

  variables {
    volume_units = { postgres-data = 1 }
    volume_paths = { postgres-data = "volumes/web/postgres-data.vmdk" }
  }

  expect_failures = [var.volume_units]
}

run "refuses_the_controllers_unit" {
  command = plan

  variables {
    volume_units = { data = 7 }
    volume_paths = { data = "volumes/web/data.vmdk" }
  }

  expect_failures = [var.volume_units]
}

run "refuses_a_shared_unit" {
  command = plan

  variables {
    volume_units = { data = 1, logs = 1 }
    volume_paths = { data = "volumes/web/data.vmdk", logs = "volumes/web/logs.vmdk" }
  }

  expect_failures = [var.volume_units]
}

run "refuses_paths_that_dont_match" {
  command = plan

  variables {
    volume_units = { data = 1 }
    volume_paths = { data = "volumes/web/other.vmdk" }
  }

  expect_failures = [var.volume_paths]
}

run "refuses_a_path_without_a_unit" {
  command = plan

  variables {
    volume_units = { data = 1 }
    volume_paths = { data = "volumes/web/data.vmdk", logs = "volumes/web/logs.vmdk" }
  }

  expect_failures = [var.volume_paths]
}
