# First boot's data (cloud-init's guestinfo, with who may sign in) is read once: another key changes nothing on a VM that
# exists, and a rebuild's new VM gets the current one (CONSOLE-SSH-KEY). Stand-in providers: nothing real is reached.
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
  ovf_path   = "/images/debian.ova"
  guestinfo  = { metadata = "web", userdata = "first key" }
}

run "made" {
  command = apply

  assert {
    condition     = nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"]) == base64encode("first key")
    error_message = "A new VM gets the user data it is given."
  }
}

run "another_key_changes_nothing" {
  command = plan

  variables {
    guestinfo = { metadata = "web", userdata = "second key" }
  }

  assert {
    condition     = nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"]) == base64encode("first key")
    error_message = "A VM that exists keeps the user data it was made with."
  }
}

run "a_rebuild_gets_the_current_key" {
  command = apply

  variables {
    rebuild   = "42"
    guestinfo = { metadata = "web", userdata = "second key" }
  }

  assert {
    condition     = nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"]) == base64encode("second key")
    error_message = "A rebuilt VM gets the user data of now."
  }
}
