# The VM's address is its own, never a Docker bridge's (VM-GUEST-ADDRESS), with stand-in providers: neither vSphere nor
# Cloudflare is reached. Each run gives the VM what its guest tools would report, as the plan would read it.
mock_provider "vsphere" {}

mock_provider "cloudflare" {
  mock_data "cloudflare_zone" {
    defaults = {
      id = "0123456789abcdef0123456789abcdef"
    }
  }
}

variables {
  name       = "shadetree"
  placement  = { datacenter_id = "dc", resource_pool_id = "pool", datastore_id = "ds", host_system_id = "host" }
  network_id = "network"
  num_cpus   = 2
  memory     = 4096
  disk_gb    = 40
  disk_label = "Hard disk 1"
  dns_zone   = "hostilecity.net"
}

run "the_providers_address_when_its_the_vms" {
  command = plan

  override_resource {
    target          = vsphere_virtual_machine.this
    override_during = plan

    values = {
      default_ip_address = "10.28.0.56"
      guest_ip_addresses = ["172.18.0.1", "10.28.0.56", "fe80::250:56ff:fe00:1"]
    }
  }

  assert {
    condition     = cloudflare_record.this[0].content == "10.28.0.56"
    error_message = "The record keeps the provider's address when it can be the VM's own: no change for existing VMs."
  }
  assert {
    condition     = output.ipv4 == "10.28.0.56"
    error_message = "The ipv4 output is the same address."
  }
}

run "never_a_docker_bridge" {
  command = plan

  # As moving shadetree into its tenant read it (2026-12-16): the provider chose Kamal's bridge.
  override_resource {
    target          = vsphere_virtual_machine.this
    override_during = plan

    values = {
      default_ip_address = "172.18.0.1"
      guest_ip_addresses = ["172.18.0.1", "172.17.0.1", "169.254.3.4", "fe80::1", "172.30.5.1", "10.28.0.56"]
    }
  }

  assert {
    condition     = cloudflare_record.this[0].content == "10.28.0.56"
    error_message = "Docker's 172.16.0.0/12, link-local and IPv6 addresses are skipped: the record takes the VM's own."
  }
  assert {
    condition     = output.ipv4 == "10.28.0.56"
    error_message = "The ipv4 output skips them too."
  }
}

run "no_record_without_an_address_of_its_own" {
  command = plan

  override_resource {
    target          = vsphere_virtual_machine.this
    override_during = plan

    values = {
      default_ip_address = "172.18.0.1"
      guest_ip_addresses = ["172.18.0.1", "127.0.0.1", "fe80::1"]
    }
  }

  expect_failures = [cloudflare_record.this]
}

run "the_test_boot_needs_no_address" {
  command = plan

  variables {
    dns_record = false
    dns_zone   = null
  }

  override_resource {
    target          = vsphere_virtual_machine.this
    override_during = plan

    values = {
      default_ip_address = "172.18.0.1"
      guest_ip_addresses = ["172.18.0.1"]
    }
  }

  assert {
    condition     = output.ipv4 == null && length(cloudflare_record.this) == 0
    error_message = "Without the record nothing stops the plan; the output is null."
  }
}
