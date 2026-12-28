# Each network's port group, from a tenants file as it always was and from one with rails (ADR 0026). No host is reached.
mock_provider "vsphere" {}

variables {
  vsphere_server   = "esxi.invalid"
  vsphere_user     = "example"
  vsphere_password = "example"
  tenants = {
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
    condition     = output.port_groups == { "shop-web" = { name = "t_shop_web", vlan = 2701 } }
    error_message = "A tenant's port group is in the state by its name."
  }
}

run "with_a_rail" {
  command = plan
  variables {
    tenants = {
      "a-name-of-24-characters-/protected" = {
        tenant  = "a-name-of-24-characters-"
        name    = "t_a_name_of_24_characters__protected"
        alias   = "opw_a_name_of_24_charact_3d4e5f"
        posture = "protected"
        vlan    = 2702
        subnet  = "10.27.192.16/28"
        gateway = "10.27.192.17"
        pool    = ["10.27.192.18", "10.27.192.30"]
        parent  = "igb1"
        vswitch = "vSwitch0"
      }
    }
  }

  assert {
    condition     = vsphere_host_port_group.tenant["a-name-of-24-characters-/protected"].name == "t_a_name_of_24_characters__protected"
    error_message = "A rail's port group is in the state by its key."
  }
}
