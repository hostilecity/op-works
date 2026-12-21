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
