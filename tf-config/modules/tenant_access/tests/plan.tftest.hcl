# The module's plan with a stand-in provider: no OPNsense is reached (ACCESS-PORTS).
mock_provider "opnsense" {}

variables {
  tenant     = "shadetree"
  interfaces = { public = "opt1", protected = "lan", private = "opt2" }
  tenants = {
    shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "public" }
    fleet     = { interface = "opt9", alias = "opw_t_fleet", posture = "protected" }
  }
  vms = {
    "stg-shadetree" = {
      host       = "stg-shadetree-vm.hostilecity.net"
      host_alias = "opw_stg_shadetree_2bca4a"
      ports = {
        https    = { alias = "opw_stg_shadetree_https_f41029", ports = ["443"], protocol = "TCP" }
        postgres = { alias = "opw_stg_shadetree_postgr_c611de", ports = ["5432"], protocol = "TCP" }
      }
    }
    "prod-shadetree" = {
      host       = "prod-shadetree-vm.hostilecity.net"
      host_alias = "opw_prod_shadetree_3c4d5e"
      ports = {
        https = { alias = "opw_prod_shadetree_https_4d5e6f", ports = ["443"], protocol = "TCP" }
      }
    }
  }
  rules = [
    { id = "r1", from = "instance", source = "lb", source_host = "lb.hostilecity.net", source_network = "protected", targets = [{ id = "g7554d1", vm = "stg-shadetree", port = "https", source_alias = "opw_stg_shadetree_g7554d_03713f" }, { id = "t2", vm = "prod-shadetree", port = "https", source_alias = "opw_prod_shadetree_t2_aaaaaa" }] },
    { id = "r2", from = "tenant", source = "fleet", note = "Health checks", targets = [{ id = "t3", vm = "stg-shadetree", port = "postgres" }] },
    { id = "r3", from = "network", source = "public", targets = [{ id = "t4", vm = "prod-shadetree", port = "https" }] },
    { id = "r4", from = "internet", targets = [{ id = "t5", vm = "stg-shadetree", port = "https", wan_port = 8443 }, { id = "t6", vm = "prod-shadetree", port = "https", wan_port = 9443 }] },
  ]
  egress = [
    { id = "e28b23c", alias = "Sentry", ports = "443", protocol = "TCP", note = "Error reporting" },
    { id = "e2", alias = "ntp_pool", ports = "8000:8010", protocol = "UDP" },
  ]
}

run "rules" {
  command = plan

  assert {
    condition     = opnsense_firewall_alias.hosts["stg-shadetree"].name == "opw_stg_shadetree_2bca4a" && opnsense_firewall_alias.hosts["stg-shadetree"].content == toset(["stg-shadetree-vm.hostilecity.net"])
    error_message = "Each targeted VM is a host alias of its DNS name."
  }
  assert {
    condition     = opnsense_firewall_alias.ports["stg-shadetree/https"].name == "opw_stg_shadetree_https_f41029" && opnsense_firewall_alias.ports["stg-shadetree/https"].type == "port"
    error_message = "Each targeted port is a port alias, keyed by VM and port."
  }
  assert {
    condition     = length(opnsense_firewall_filter.targets) == 4 && length(opnsense_firewall_filter.internet) == 2
    error_message = "Each target is one filter of its own, an internet target a filter and a port forward."
  }
  assert {
    condition     = opnsense_firewall_filter.targets["g7554d1"].interface.interface == toset(["lan"]) && opnsense_firewall_filter.targets["g7554d1"].filter.source.net == "opw_stg_shadetree_g7554d_03713f"
    error_message = "A legacy VM's target is on its network's interface, from its own source alias."
  }
  assert {
    condition     = opnsense_firewall_filter.targets["g7554d1"].filter.destination.net == "opw_stg_shadetree_2bca4a" && opnsense_firewall_filter.targets["g7554d1"].filter.destination.port == "opw_stg_shadetree_https_f41029"
    error_message = "A target goes to its VM's host alias on its port's alias."
  }
  assert {
    condition     = opnsense_firewall_filter.targets["t3"].interface.interface == toset(["opt9"]) && opnsense_firewall_filter.targets["t3"].filter.source.net == "opw_t_fleet"
    error_message = "A tenant's target is on the source tenant's interface, from its /28's alias."
  }
  assert {
    condition     = opnsense_firewall_filter.targets["t4"].interface.interface == toset(["opt1"]) && opnsense_firewall_filter.targets["t4"].filter.source.net == "opt1"
    error_message = "A legacy network's target is from the network's interface net."
  }
  assert {
    condition     = opnsense_firewall_nat_port_forward.internet["t5"].destination.port == "8443" && opnsense_firewall_nat_port_forward.internet["t5"].target.port == "443" && opnsense_firewall_nat_port_forward.internet["t6"].destination.port == "9443"
    error_message = "Each internet target forwards its own WAN port to its port."
  }
  assert {
    condition     = opnsense_firewall_nat_port_forward.internet["t5"].description == "opw shadetree rule r4 target t5 stg shadetree https from the internet"
    error_message = "A port forward's description keeps to letters, digits, spaces and dots."
  }
  assert {
    condition     = alltrue([for r in values(opnsense_firewall_filter.targets) : startswith(r.description, "opw shadetree rule ")])
    error_message = "Every rule is described as the console's, naming the tenant."
  }
  assert {
    condition     = opnsense_firewall_filter.egress["e28b23c"].interface.interface == toset(["opt10"]) && opnsense_firewall_filter.egress["e28b23c"].filter.source.net == "opw_t_shadetree"
    error_message = "Egress is the tenant's: on its interface, from its /28's alias."
  }
  assert {
    condition     = opnsense_firewall_filter.egress["e2"].filter.destination.port == "8000-8010"
    error_message = "A rule's port range uses a dash."
  }
  assert {
    condition     = length(opnsense_firewall_alias.sources) == 2
    error_message = "Each legacy VM target has its own source alias."
  }
}

run "egress_only" {
  command = plan
  variables {
    vms   = {}
    rules = []
  }

  assert {
    condition     = length(opnsense_firewall_alias.hosts) == 0 && length(opnsense_firewall_filter.egress) == 2
    error_message = "A tenant with outbound rules only declares no VM."
  }
}

run "target_not_declared" {
  command = plan
  variables {
    rules = [{ id = "r2", from = "tenant", source = "fleet", targets = [{ id = "t3", vm = "stg-shadetree", port = "metrics" }] }]
  }
  expect_failures = [var.rules]
}

run "target_id_twice" {
  command = plan
  variables {
    rules = [
      { id = "r2", from = "tenant", source = "fleet", targets = [{ id = "t3", vm = "stg-shadetree", port = "https" }] },
      { id = "r3", from = "network", source = "public", targets = [{ id = "t3", vm = "prod-shadetree", port = "https" }] },
    ]
  }
  expect_failures = [var.rules]
}

run "rule_without_targets" {
  command = plan
  variables {
    rules = [{ id = "r2", from = "tenant", source = "fleet", targets = [] }]
  }
  expect_failures = [var.rules]
}

run "internet_target_without_wan_port" {
  command = plan
  variables {
    rules = [{ id = "r4", from = "internet", targets = [{ id = "t5", vm = "stg-shadetree", port = "https" }] }]
  }
  expect_failures = [var.rules]
}

run "wan_port_twice" {
  command = plan
  variables {
    rules = [{ id = "r4", from = "internet", targets = [{ id = "t5", vm = "stg-shadetree", port = "https", wan_port = 8443 }, { id = "t6", vm = "prod-shadetree", port = "https", wan_port = 8443 }] }]
  }
  expect_failures = [var.rules]
}

run "tenant_not_ready" {
  command = plan
  variables {
    tenants = { fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "protected" } }
    rules   = []
  }
  expect_failures = [var.tenants]
}

run "source_tenant_not_ready" {
  command = plan
  variables {
    rules = [{ id = "r2", from = "tenant", source = "homealert", targets = [{ id = "t3", vm = "stg-shadetree", port = "https" }] }]
  }
  expect_failures = [var.tenants]
}

run "protected_tenant_takes_no_internet_rule" {
  command = plan
  variables {
    tenants = { shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "protected" } }
    rules   = [{ id = "r4", from = "internet", targets = [{ id = "t5", vm = "stg-shadetree", port = "https", wan_port = 8443 }] }]
  }
  expect_failures = [var.tenants]
}

# A private tenant takes rules only from protected tenants (ADR 0024).
run "private_tenant_takes_a_protected_tenant" {
  command = plan
  variables {
    tenants = {
      shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "private" }
      fleet     = { interface = "opt9", alias = "opw_t_fleet", posture = "protected" }
    }
    rules = [{ id = "r2", from = "tenant", source = "fleet", targets = [{ id = "t3", vm = "stg-shadetree", port = "postgres" }] }]
  }

  assert {
    condition     = opnsense_firewall_filter.targets["t3"].filter.source.net == "opw_t_fleet"
    error_message = "A private tenant takes a rule from a protected tenant."
  }
}

run "private_tenant_takes_no_legacy_network" {
  command = plan
  variables {
    tenants = { shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "private" } }
    rules   = [{ id = "r3", from = "network", source = "public", targets = [{ id = "t4", vm = "prod-shadetree", port = "https" }] }]
  }
  expect_failures = [var.tenants]
}

# The VPN (ADR 0024 as amended 2026-12-30): a network with an interface of its own.
run "vpn" {
  command = plan
  variables {
    interfaces = { public = "opt1", vpn = "opt12" }
    rules = [
      { id = "r1", from = "network", source = "vpn", targets = [{ id = "t1", vm = "stg-shadetree", port = "https" }] },
      { id = "r2", from = "network", source = "public", targets = [{ id = "t2", vm = "stg-shadetree", port = "https" }] },
    ]
  }

  assert {
    condition     = opnsense_firewall_filter.targets["t1"].interface.interface == toset(["opt12"]) && opnsense_firewall_filter.targets["t1"].filter.source.net == "opt12" && opnsense_firewall_filter.targets["t1"].filter.destination.net == "opw_stg_shadetree_2bca4a"
    error_message = "The VPN's target is on its own interface, from that interface's net, to the instance."
  }
  assert {
    condition     = opnsense_firewall_filter.targets["t1"].source_routing.disable_reply_to == true && toset(local.from_vpn) == toset(["t1"])
    error_message = "Only the VPN's rules turn reply-to off."
  }
}

run "vpn_without_interface" {
  command = plan
  variables {
    rules = [{ id = "r1", from = "network", source = "vpn", targets = [{ id = "t1", vm = "stg-shadetree", port = "https" }] }]
  }
  expect_failures = [var.interfaces]
}

run "protected_tenant_takes_the_vpn" {
  command = plan
  variables {
    interfaces = { vpn = "opt12" }
    tenants    = { shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "protected" } }
    rules      = [{ id = "r1", from = "network", source = "vpn", targets = [{ id = "t1", vm = "stg-shadetree", port = "https" }] }]
    egress     = []
  }

  assert {
    condition     = length(opnsense_firewall_filter.targets) == 1
    error_message = "A protected tenant takes a rule from the VPN."
  }
}

run "private_tenant_takes_no_vpn" {
  command = plan
  variables {
    interfaces = { vpn = "opt12" }
    tenants    = { shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "private" } }
    rules      = [{ id = "r1", from = "network", source = "vpn", targets = [{ id = "t1", vm = "stg-shadetree", port = "https" }] }]
  }
  expect_failures = [var.tenants]
}

run "private_tenant_takes_no_public_tenant" {
  command = plan
  variables {
    tenants = {
      shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "private" }
      lb        = { interface = "opt11", alias = "opw_t_lb", posture = "public" }
    }
    rules = [{ id = "r2", from = "tenant", source = "lb", targets = [{ id = "t3", vm = "stg-shadetree", port = "postgres" }] }]
  }
  expect_failures = [var.tenants]
}

run "network_without_interface" {
  command = plan
  variables {
    interfaces = { protected = "lan" }
  }
  expect_failures = [var.interfaces]
}

run "bad_host_alias" {
  command = plan
  variables {
    vms = {
      "stg-shadetree" = { host = "stg-shadetree-vm.hostilecity.net", host_alias = "op-works:stg", ports = {} }
    }
    rules = []
  }
  expect_failures = [var.vms]
}

run "internet_target_on_a_range" {
  command = plan
  variables {
    vms = {
      "stg-shadetree" = { host = "stg-shadetree-vm.hostilecity.net", host_alias = "opw_stg_shadetree_2bca4a", ports = { app = { alias = "opw_stg_shadetree_app_aaaaaa", ports = ["8000:8010"], protocol = "TCP" } } }
    }
    rules = [{ id = "r4", from = "internet", targets = [{ id = "t5", vm = "stg-shadetree", port = "app", wan_port = 8443 }] }]
  }
  expect_failures = [var.rules]
}

run "egress_to_the_consoles_own_alias" {
  command = plan
  variables {
    egress = [{ id = "e3", alias = "opw_t_fleet", ports = "443", protocol = "TCP" }]
  }
  expect_failures = [var.egress]
}

run "egress_on_a_bad_port" {
  command = plan
  variables {
    egress = [{ id = "e3", alias = "Sentry", ports = "https", protocol = "ICMP" }]
  }
  expect_failures = [var.egress]
}

# A note is only ever text, whatever is before its ${ or %{: these are written as the console writes them
# (Generated::TenantAccessFile#text, whose spec reads them here), and each must read back as it was typed.
run "notes_are_text" {
  command = plan

  variables {
    egress = [
      { id = "e1", alias = "Sentry", ports = "443", protocol = "TCP", note = "$${x} %%{x}" },
      { id = "e2", alias = "Sentry", ports = "444", protocol = "TCP", note = "$$${x} %%%{x}" },
      { id = "e3", alias = "Sentry", ports = "445", protocol = "TCP", note = "$$$${x} %%%%{x}" },
      { id = "e4", alias = "Sentry", ports = "446", protocol = "TCP", note = "%$${x} $%%{x} \\$${x}" },
    ]
  }

  assert {
    condition = tolist([for e in var.egress : e.note]) == tolist([
      join("{x}", ["$", " %", ""]),
      join("{x}", ["$$", " %%", ""]),
      join("{x}", ["$$$", " %%%", ""]),
      join("{x}", ["%$", " $%", " \\$", ""]),
    ])
    error_message = "A note's template sequences are text, however many $ or % come first."
  }
}

# A tenant with rails (ADR 0026) and nothing under its own name: each instance and outbound rule says which it is on, and
# the limits are those of the rail that a target is on.
run "rails" {
  command = plan
  variables {
    tenants = {
      "shadetree/public"    = { interface = "opt10", alias = "opw_shadetree_public_0a1b2c", posture = "public" }
      "shadetree/protected" = { interface = "opt11", alias = "opw_shadetree_protected_1a2b3", posture = "protected" }
      "shadetree/private"   = { interface = "opt12", alias = "opw_shadetree_private_2a3b4c", posture = "private" }
      "fleet/protected"     = { interface = "opt9", alias = "opw_fleet_protected_3a4b5c", posture = "protected" }
    }
    vms = {
      "web" = { rail = "shadetree/public", host = "web.example.net", host_alias = "opw_web_aaaaaa", ports = { https = { alias = "opw_web_https_aaaaaa", ports = ["443"], protocol = "TCP" } } }
      "db"  = { rail = "shadetree/private", host = "db.example.net", host_alias = "opw_db_aaaaaa", ports = { postgres = { alias = "opw_db_postgres_aaaaaa", ports = ["5432"], protocol = "TCP" } } }
    }
    rules = [
      { id = "r1", from = "internet", targets = [{ id = "t1", vm = "web", port = "https", wan_port = 8443 }] },
      { id = "r2", from = "tenant", source = "fleet/protected", targets = [{ id = "t2", vm = "db", port = "postgres" }, { id = "t3", vm = "web", port = "https" }] },
    ]
    egress = [{ id = "e1", rail = "shadetree/protected", alias = "Sentry", ports = "443", protocol = "TCP" }]
  }

  assert {
    condition     = opnsense_firewall_filter.targets["t2"].interface.interface == toset(["opt9"]) && opnsense_firewall_filter.targets["t2"].filter.source.net == "opw_fleet_protected_3a4b5c"
    error_message = "A rule from a rail is on its interface, from its alias."
  }
  assert {
    condition     = length(opnsense_firewall_filter.internet) == 1
    error_message = "A public rail takes the internet beside a private one."
  }
  assert {
    condition     = opnsense_firewall_filter.egress["e1"].interface.interface == toset(["opt11"]) && opnsense_firewall_filter.egress["e1"].filter.source.net == "opw_shadetree_protected_1a2b3"
    error_message = "An outbound rule is on the interface of the rail it names, from its alias."
  }
}

run "private_rail_takes_no_public_one" {
  command = plan
  variables {
    tenants = {
      shadetree           = { interface = "opt10", alias = "opw_t_shadetree", posture = "public" }
      "shadetree/private" = { interface = "opt12", alias = "opw_shadetree_private_2a3b4c", posture = "private" }
      lb                  = { interface = "opt11", alias = "opw_t_lb", posture = "public" }
    }
    vms = {
      "db" = { rail = "shadetree/private", host = "db.example.net", host_alias = "opw_db_aaaaaa", ports = { postgres = { alias = "opw_db_postgres_aaaaaa", ports = ["5432"], protocol = "TCP" } } }
    }
    rules = [{ id = "r2", from = "tenant", source = "lb", targets = [{ id = "t2", vm = "db", port = "postgres" }] }]
  }
  expect_failures = [var.tenants]
}

run "protected_rail_takes_no_internet_rule" {
  command = plan
  variables {
    tenants = {
      shadetree             = { interface = "opt10", alias = "opw_t_shadetree", posture = "public" }
      "shadetree/protected" = { interface = "opt11", alias = "opw_shadetree_protected_1a2b3", posture = "protected" }
    }
    vms = {
      "app" = { rail = "shadetree/protected", host = "app.example.net", host_alias = "opw_app_aaaaaa", ports = { https = { alias = "opw_app_https_aaaaaa", ports = ["443"], protocol = "TCP" } } }
    }
    rules = [{ id = "r1", from = "internet", targets = [{ id = "t1", vm = "app", port = "https", wan_port = 8443 }] }]
  }
  expect_failures = [var.tenants]
}

run "rail_not_ready" {
  command = plan
  variables {
    vms    = {}
    rules  = []
    egress = [{ id = "e1", rail = "shadetree/private", alias = "Sentry", ports = "443", protocol = "TCP" }]
  }
  expect_failures = [var.tenants]
}

run "another_tenants_rail" {
  command = plan
  variables {
    tenants = {
      shadetree         = { interface = "opt10", alias = "opw_t_shadetree", posture = "public" }
      "fleet/protected" = { interface = "opt9", alias = "opw_fleet_protected_3a4b5c", posture = "protected" }
    }
    vms    = {}
    rules  = []
    egress = [{ id = "e1", rail = "fleet/protected", alias = "Sentry", ports = "443", protocol = "TCP" }]
  }
  expect_failures = [var.egress]
}

# Between a tenant's own rails (ADR 0026 section 4).
run "openings" {
  command = plan
  variables {
    tenants = {
      "shadetree/public"    = { interface = "opt10", alias = "opw_shadetree_public_0a1b2c", posture = "public" }
      "shadetree/protected" = { interface = "opt11", alias = "opw_shadetree_protected_1a2b3", posture = "protected" }
      "shadetree/private"   = { interface = "opt12", alias = "opw_shadetree_private_2a3b4c", posture = "private" }
    }
    vms = {
      "web" = { rail = "shadetree/protected", host = "web.example.net", host_alias = "opw_web_aaaaaa", ports = { https = { alias = "opw_web_https_aaaaaa", ports = ["443"], protocol = "TCP" } } }
      "db"  = { rail = "shadetree/private", host = "db.example.net", host_alias = "opw_db_aaaaaa", ports = { postgres = { alias = "opw_db_postgres_aaaaaa", ports = ["5432"], protocol = "TCP" } } }
    }
    rules  = []
    egress = []
    openings = [
      { id = "o1", rail = "shadetree/public", vm = "web", port = "https" },
      { id = "o2", rail = "shadetree/protected", vm = "db", port = "postgres" },
    ]
  }

  assert {
    condition     = opnsense_firewall_filter.openings["o1"].interface.interface == toset(["opt10"]) && opnsense_firewall_filter.openings["o1"].filter.source.net == "opw_shadetree_public_0a1b2c"
    error_message = "An opening is on the interface of the rail in front, from its alias."
  }
  assert {
    condition     = opnsense_firewall_filter.openings["o2"].filter.destination.net == "opw_db_aaaaaa" && opnsense_firewall_filter.openings["o2"].filter.destination.port == "opw_db_postgres_aaaaaa"
    error_message = "An opening goes to the instance's alias, on its port's."
  }
  assert {
    condition     = length(opnsense_firewall_filter.targets) == 0
    error_message = "An opening is no rule of another tenant's."
  }
}

run "public_never_opens_private" {
  command = plan
  variables {
    tenants = {
      "shadetree/public"  = { interface = "opt10", alias = "opw_shadetree_public_0a1b2c", posture = "public" }
      "shadetree/private" = { interface = "opt12", alias = "opw_shadetree_private_2a3b4c", posture = "private" }
    }
    vms = {
      "db" = { rail = "shadetree/private", host = "db.example.net", host_alias = "opw_db_aaaaaa", ports = { postgres = { alias = "opw_db_postgres_aaaaaa", ports = ["5432"], protocol = "TCP" } } }
    }
    rules    = []
    egress   = []
    openings = [{ id = "o1", rail = "shadetree/public", vm = "db", port = "postgres" }]
  }
  expect_failures = [var.tenants]
}

run "nothing_opens_backwards" {
  command = plan
  variables {
    tenants = {
      "shadetree/public"    = { interface = "opt10", alias = "opw_shadetree_public_0a1b2c", posture = "public" }
      "shadetree/protected" = { interface = "opt11", alias = "opw_shadetree_protected_1a2b3", posture = "protected" }
    }
    vms = {
      "edge" = { rail = "shadetree/public", host = "edge.example.net", host_alias = "opw_edge_aaaaaa", ports = { https = { alias = "opw_edge_https_aaaaaa", ports = ["443"], protocol = "TCP" } } }
    }
    rules    = []
    egress   = []
    openings = [{ id = "o1", rail = "shadetree/protected", vm = "edge", port = "https" }]
  }
  expect_failures = [var.tenants]
}

run "another_tenant_opens_nothing" {
  command = plan
  variables {
    tenants = {
      "shadetree/protected" = { interface = "opt11", alias = "opw_shadetree_protected_1a2b3", posture = "protected" }
      "fleet/public"        = { interface = "opt9", alias = "opw_fleet_public_3a4b5c", posture = "public" }
    }
    vms = {
      "web" = { rail = "shadetree/protected", host = "web.example.net", host_alias = "opw_web_aaaaaa", ports = { https = { alias = "opw_web_https_aaaaaa", ports = ["443"], protocol = "TCP" } } }
    }
    rules    = []
    egress   = []
    openings = [{ id = "o1", rail = "fleet/public", vm = "web", port = "https" }]
  }
  expect_failures = [var.openings]
}
