# An instance's deploy key (DEPLOY-KEY-INSTANCE) is in a file beside the instance's own, which first boot's data alone reads. One
# that comes, changes or goes plans nothing for an instance that exists, and a file that is gone stops no plan. A new or rebuilt
# instance gets the key of then. Stand-in providers: nothing real is reached, and the keys are made up.
mock_provider "vsphere" {}

mock_provider "cloudflare" {}

variables {
  name       = "web"
  placement  = { datacenter_id = "dc", resource_pool_id = "pool", datastore_id = "ds", host_system_id = "host" }
  network_id = "network"
  num_cpus   = 1
  memory     = 2048
  disk_gb    = 20
  disk_label = "disk0"
  dns_zone   = "example.net"
  dns_record = false # which would need an address the stand-in VM has not
  ovf_path   = "/images/debian.ova"
}

run "none" {
  command = apply

  module {
    source = "./tests/deploy_key/none"
  }

  assert {
    condition     = strcontains(nonsensitive(output.guestinfo.userdata), "AAAAOWNER laptop\n") && !strcontains(nonsensitive(output.guestinfo.userdata), "web-deploy-key")
    error_message = "Without its file there is no deploy key, and the plan goes on."
  }
}

run "first" {
  command = apply

  module {
    source = "./tests/deploy_key/first"
  }

  assert {
    condition     = strcontains(nonsensitive(output.guestinfo.userdata), "\n      - ssh-ed25519 AAAAOWNER laptop\n      - ssh-ed25519 AAAAFIRST web-deploy-key\n")
    error_message = "First boot gets the key beside the others, on a line of its own."
  }
}

run "second" {
  command = apply

  module {
    source = "./tests/deploy_key/second"
  }

  assert {
    condition     = strcontains(nonsensitive(output.guestinfo.userdata), "\n      - ssh-ed25519 AAAAOWNER laptop\n      - ssh-ed25519 AAAASECOND web-deploy-key\n")
    error_message = "First boot gets the key beside the others, on a line of its own."
  }
}

run "made_without_one" {
  command = apply

  variables {
    guestinfo = run.none.guestinfo
  }

  assert {
    condition     = !strcontains(base64decode(nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"])), "web-deploy-key")
    error_message = "An instance without a deploy key is made without one."
  }
}

run "one_comes" {
  command = plan

  variables {
    guestinfo = run.first.guestinfo
  }

  assert {
    condition     = nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"]) == base64encode(nonsensitive(run.none.guestinfo.userdata))
    error_message = "The VM that exists keeps the data it was made with: nothing of it changes."
  }

  assert {
    condition     = vsphere_virtual_machine.this.id != ""
    error_message = "The VM that exists is kept: a new one's id isn't known before it is made."
  }
}

run "rebuilt" {
  command = apply

  variables {
    rebuild   = "42"
    guestinfo = run.first.guestinfo
  }

  assert {
    condition     = strcontains(base64decode(nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"])), "AAAAFIRST web-deploy-key")
    error_message = "A rebuilt instance gets the key of then."
  }
}

run "it_changes" {
  command = plan

  variables {
    rebuild   = "42"
    guestinfo = run.second.guestinfo
  }

  assert {
    condition     = nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"]) == base64encode(nonsensitive(run.first.guestinfo.userdata))
    error_message = "The VM that exists keeps the data it was made with: nothing of it changes."
  }

  assert {
    condition     = vsphere_virtual_machine.this.id != ""
    error_message = "The VM that exists is kept: a new one's id isn't known before it is made."
  }
}

run "it_goes" {
  command = plan

  variables {
    rebuild   = "42"
    guestinfo = run.none.guestinfo
  }

  assert {
    condition     = nonsensitive(vsphere_virtual_machine.this.extra_config["guestinfo.userdata"]) == base64encode(nonsensitive(run.first.guestinfo.userdata))
    error_message = "The VM that exists keeps the data it was made with: nothing of it changes."
  }

  assert {
    condition     = vsphere_virtual_machine.this.id != ""
    error_message = "The VM that exists is kept: a new one's id isn't known before it is made."
  }
}
