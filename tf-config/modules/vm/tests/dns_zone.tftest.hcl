# The record's zone, looked up by name (VM-DNS-ZONE), with stand-in providers: neither vSphere nor Cloudflare is reached.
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
  ovf_path   = "/rails/storage/images/debian13.ova"
  dns_zone   = "hostilecity.net"
}

run "zone_by_name" {
  command = plan

  assert {
    condition     = data.cloudflare_zone.this[0].name == "hostilecity.net"
    error_message = "The zone is looked up by the name the instance file gives."
  }
  assert {
    condition     = cloudflare_record.this[0].zone_id == "0123456789abcdef0123456789abcdef"
    error_message = "The record is in the zone found by that name."
  }
  assert {
    condition     = cloudflare_record.this[0].ttl == 300
    error_message = "The record lives 5 minutes, so a new address is known within minutes."
  }
  assert {
    condition     = cloudflare_record.this[0].name == "web-vm"
    error_message = "The record's name is <name>-vm in the zone."
  }
}

run "no_record_no_lookup" {
  command = plan

  variables {
    dns_record = false
    dns_zone   = null
  }

  assert {
    condition     = length(data.cloudflare_zone.this) == 0 && length(cloudflare_record.this) == 0
    error_message = "Without the record (the image test boot), no zone is looked up."
  }
}

run "zone_required_with_record" {
  command = plan

  variables {
    dns_zone = null
  }

  expect_failures = [var.dns_zone]
}
