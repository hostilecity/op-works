# The full name first boot gives a VM (INSTANCE-RENAME): its DNS name in its zone, <hostname>-vm unless the instance file
# says another.

run "follows_the_hostname" {
  command = plan

  variables {
    hostname = "shop-1"
  }

  assert {
    condition     = strcontains(nonsensitive(output.guestinfo.userdata), "\nhostname: shop-1\nfqdn: shop-1-vm.hostilecity.net\n")
    error_message = "Without a DNS name, the full name is <hostname>-vm in the default zone."
  }
}

run "takes_the_dns_name" {
  command = plan

  variables {
    hostname = "shop-1"
    dns_name = "store"
    domain   = "example.net"
  }

  assert {
    condition     = strcontains(nonsensitive(output.guestinfo.userdata), "\nhostname: shop-1\nfqdn: store.example.net\n")
    error_message = "With a DNS name, the full name is that name in its zone."
  }
}

# UBI-TEMPLATE: an apt: block in user data replaces the image's own (images/scripts/base.sh), and a first boot then writes
# Ubuntu's default sources back.
run "leaves_the_images_apt_sources_alone" {
  command = plan

  variables {
    hostname = "shop-1"
  }

  assert {
    condition     = !strcontains(nonsensitive(output.guestinfo.userdata), "\napt:") || strcontains(nonsensitive(output.guestinfo.userdata), "\n  preserve_sources_list: true\n")
    error_message = "User data with an apt: block must say preserve_sources_list: true in it."
  }
}

# UBI-GATES: the baseline check goes to the image test boot's VM only. User data that changed for an instance would replace it.
run "gives_an_instance_no_baseline_check" {
  command = plan

  variables {
    hostname      = "shop-1"
    test_baseline = { script = "print('ok')", expected = "{}" }
  }

  assert {
    condition     = !strcontains(nonsensitive(output.guestinfo.userdata), "baseline")
    error_message = "Only a VM in test mode (test_disk_gb) is compared with a baseline."
  }
}

run "gives_the_test_boot_its_baseline_check" {
  command = plan

  variables {
    hostname      = "test-1"
    test_disk_gb  = 20
    test_baseline = { script = file("../../../images/check-baseline.py"), expected = jsonencode(yamldecode(file("../../../images/baselines/ubuntu2604.yml"))) }
  }

  assert {
    condition     = length(regexall("path: /root/(?:check-baseline.py|baseline.json)\n", nonsensitive(output.guestinfo.userdata))) == 2
    error_message = "The test boot's VM gets the check and what it is compared with."
  }

  assert {
    condition     = contains([for file in yamldecode(nonsensitive(output.guestinfo.userdata)).write_files : file.path], "/root/baseline.json")
    error_message = "The user data must still be YAML."
  }

  assert {
    condition     = length(base64encode(nonsensitive(output.guestinfo.userdata))) < 60000
    error_message = "The host gives a guest at most 64 KB in one value."
  }
}

run "leaves_the_test_boot_without_one_as_it_was" {
  command = plan

  variables {
    hostname     = "test-1"
    test_disk_gb = 20
  }

  assert {
    condition     = !strcontains(nonsensitive(output.guestinfo.userdata), "check-baseline")
    error_message = "Without a baseline the test boot has no such gate."
  }
}
