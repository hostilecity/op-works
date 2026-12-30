# The network project's tenants, from a tenants file as it always was and from one with rails (ADR 0026): what each is
# called in the state and in OPNsense. No OPNsense is reached.
mock_provider "opnsense" {}

variables {
  opnsense_url        = "https://192.0.2.1"
  opnsense_api_key    = "example"
  opnsense_api_secret = "example"
  tenant_management   = { management = { interface = "lan", net = "10.27.0.0/24" } }
  # As the console writes them today: no tenant and no alias.
  tenants = {
    "payments" = {
      name      = "t_payments"
      posture   = "public"
      vlan      = 2801
      subnet    = "10.28.192.0/28"
      gateway   = "10.28.192.1"
      pool      = ["10.28.192.2", "10.28.192.14"]
      parent    = "igb2"
      vswitch   = "vSwitch1"
      interface = "opt5"
    }
    "shop-web" = {
      name    = "t_shop_web"
      posture = "protected"
      vlan    = 2701
      subnet  = "10.27.192.0/28"
      gateway = "10.27.192.1"
      pool    = ["10.27.192.2", "10.27.192.14"]
      parent  = "igb1"
      vswitch = "vSwitch0"
    }
  }
}

run "as_it_always_was" {
  command = plan

  assert {
    condition     = toset(keys(module.tenant)) == toset(["payments", "shop-web"])
    error_message = "A tenant's objects are in the state by its name."
  }
  assert {
    condition     = local.tenant_access == { payments = { interface = "opt5", alias = "opw_t_payments", posture = "public" } }
    error_message = "A tenant's alias is opw_ and its interface's name, and one with no interface yet has no rules."
  }
}

# A tenant with its first network under its own name, and one with none there.
run "with_rails" {
  command = plan
  variables {
    tenants = {
      "payments" = {
        name      = "t_payments"
        posture   = "public"
        vlan      = 2801
        subnet    = "10.28.192.0/28"
        gateway   = "10.28.192.1"
        pool      = ["10.28.192.2", "10.28.192.14"]
        parent    = "igb2"
        vswitch   = "vSwitch1"
        interface = "opt5"
      }
      "payments/private" = {
        tenant    = "payments"
        name      = "t_payments_private"
        alias     = "opw_payments_private_0a1b2c"
        posture   = "private"
        vlan      = 2901
        subnet    = "10.29.192.0/28"
        gateway   = "10.29.192.1"
        pool      = ["10.29.192.2", "10.29.192.14"]
        parent    = "igb3"
        vswitch   = "vSwitch2"
        interface = "opt6"
      }
      "a-name-of-24-characters-/protected" = {
        tenant    = "a-name-of-24-characters-"
        name      = "t_a_name_of_24_characters__protected"
        alias     = "opw_a_name_of_24_charact_3d4e5f"
        posture   = "protected"
        vlan      = 2702
        subnet    = "10.27.192.16/28"
        gateway   = "10.27.192.17"
        pool      = ["10.27.192.18", "10.27.192.30"]
        parent    = "igb1"
        vswitch   = "vSwitch0"
        interface = "opt7"
      }
    }
  }

  assert {
    condition     = local.tenant_access["payments"] == { interface = "opt5", alias = "opw_t_payments", posture = "public" }
    error_message = "The network that a tenant had keeps its names when another is beside it."
  }
  assert {
    condition     = local.tenant_access["payments/private"] == { interface = "opt6", alias = "opw_payments_private_0a1b2c", posture = "private" }
    error_message = "A rail has the alias that its entry says."
  }
  assert {
    condition     = local.tenant_access["a-name-of-24-characters-/protected"].alias == "opw_a_name_of_24_charact_3d4e5f"
    error_message = "The longest name fits, with nothing under the tenant's own name."
  }
}

# The VPN's interface (ADR 0024 as amended 2026-12-30).
run "vpn_on_its_own_interface" {
  command = plan
  variables {
    network_interfaces = { public = "opt1", protected = "lan", private = "opt2", vpn = "opt20" }
  }

  assert {
    condition     = var.network_interfaces["vpn"] == "opt20"
    error_message = "The VPN's own interface is taken."
  }
}

run "vpn_on_a_group" {
  command = plan
  variables {
    network_interfaces = { public = "opt1", vpn = "wireguard" }
  }
  expect_failures = [var.network_interfaces]
}

run "vpn_on_another_networks_interface" {
  command = plan
  variables {
    network_interfaces = { public = "opt1", vpn = "opt1" }
  }
  expect_failures = [var.network_interfaces]
}

# payments' interface is opt5 above.
run "vpn_on_a_tenants_interface" {
  command = plan
  variables {
    network_interfaces = { public = "opt1", vpn = "opt5" }
  }
  expect_failures = [var.network_interfaces]
}

# The setting was right until a tenant's network was given its number.
run "vpn_on_the_interface_of_a_tenant_added_later" {
  command = plan
  variables {
    network_interfaces = { public = "opt1", vpn = "opt20" }
    tenants = {
      "lab/private" = {
        name      = "t_lab_private"
        tenant    = "lab"
        alias     = "opw_lab_private_0a1b2c"
        posture   = "private"
        vlan      = 2901
        subnet    = "10.29.192.0/28"
        gateway   = "10.29.192.1"
        pool      = ["10.29.192.2", "10.29.192.14"]
        parent    = "igb3"
        vswitch   = "vSwitch2"
        interface = "opt20"
      }
    }
  }
  expect_failures = [var.network_interfaces]
}

run "vpn_on_wans_interface" {
  command = plan
  variables {
    network_interfaces = { public = "opt1", vpn = "opt3" }
    wan_interface      = "opt3"
  }
  expect_failures = [var.network_interfaces]
}
