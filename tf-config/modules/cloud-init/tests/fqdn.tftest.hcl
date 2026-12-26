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
