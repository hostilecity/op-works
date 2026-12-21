# The rebuild marker (ADR 0017, VOLUME-REBUILD), with stand-in providers: neither vSphere nor Cloudflare is reached.
# What a new marker plans (the VM replaced, its volumes kept) is the console's plan check's to refuse otherwise
# (Runs::TerraformPlan#rebuild_refusals); the spike ran the replace itself (#142).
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

run "no_marker" {
  command = plan

  assert {
    condition     = terraform_data.rebuild.input == null
    error_message = "Without a rebuild, the marker is null."
  }
}

run "marker_is_the_change" {
  command = plan

  variables {
    rebuild = "42"
  }

  assert {
    condition     = terraform_data.rebuild.input == "42"
    error_message = "The marker holds the rebuild's change id."
  }
}

run "refuses_a_marker_that_isnt_an_id" {
  command = plan

  variables {
    rebuild = "now"
  }

  expect_failures = [var.rebuild]
}

run "no_mac_pinned" {
  command = plan

  assert {
    condition     = vsphere_virtual_machine.this.network_interface[0].use_static_mac == false
    error_message = "Without a static MAC address, ESXi generates one, as before."
  }
}

run "static_mac_kept" {
  command = plan

  variables {
    rebuild     = "42"
    mac_address = "00:50:56:00:00:01"
  }

  assert {
    condition     = vsphere_virtual_machine.this.network_interface[0].use_static_mac && vsphere_virtual_machine.this.network_interface[0].mac_address == "00:50:56:00:00:01"
    error_message = "The console-assigned MAC address is set, static."
  }
}

run "static_mac_top_of_range" {
  command = plan

  variables {
    mac_address = "00:50:56:3f:ff:ff"
  }

  assert {
    condition     = vsphere_virtual_machine.this.network_interface[0].mac_address == "00:50:56:3f:ff:ff"
    error_message = "The last address of ESXi's static range is taken."
  }
}

run "refuses_a_mac_that_isnt_one" {
  command = plan

  variables {
    mac_address = "00:50:56:00:00"
  }

  expect_failures = [var.mac_address]
}

run "refuses_an_esxi_generated_mac" {
  command = plan

  variables {
    mac_address = "00:0c:29:aa:bb:cc"
  }

  expect_failures = [var.mac_address]
}

run "refuses_a_mac_above_the_static_range" {
  command = plan

  variables {
    mac_address = "00:50:56:40:00:00"
  }

  expect_failures = [var.mac_address]
}

run "refuses_an_uppercase_mac" {
  command = plan

  variables {
    mac_address = "00:50:56:0A:00:01"
  }

  expect_failures = [var.mac_address]
}
