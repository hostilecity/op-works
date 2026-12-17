# The module's plan with a stand-in provider: no OPNsense is reached (ACCESS-POLICIES).
mock_provider "opnsense" {}

variables {
  name       = "fleet-db"
  host       = "fleet-vm.hostilecity.net"
  host_alias = "opw_fleet"
  network    = "protected"
  interfaces = { public = "opt1", protected = "lan", private = "opt2" }
  exposures = {
    "agent-api" = { alias = "opw_fleet_agent_api", ports = ["443"], protocol = "TCP" }
    postgres    = { alias = "opw_fleet_postgres", ports = ["5432"], protocol = "TCP" }
  }
  grants = [
    { id = "g1", exposure = "postgres", from = "instance", source = "ci", source_host = "ci-vm.hostilecity.net", source_alias = "opw_fleet_g1", source_network = "private" },
    { id = "g2", exposure = "agent-api", from = "network", source = "public" },
    { id = "g3", exposure = "agent-api", from = "internet", wan_port = 8443 },
  ]
  egress = [
    { id = "e1", alias = "fastly_public", ports = "443", protocol = "TCP" },
    { id = "e2", alias = "ntp_pool", ports = "8000:8010", protocol = "UDP" },
  ]
}

run "rules" {
  command = plan

  assert {
    condition     = opnsense_firewall_alias.host.content == toset(["fleet-vm.hostilecity.net"]) && opnsense_firewall_alias.host.type == "host"
    error_message = "The instance is a host alias of its DNS name."
  }
  assert {
    condition     = opnsense_firewall_filter.instance_grants["g1"].interface.interface == toset(["opt2"])
    error_message = "An instance grant is on the source's network interface."
  }
  assert {
    condition     = opnsense_firewall_filter.network_grants["g2"].filter.source.net == "opt1"
    error_message = "A network grant's source is the network's interface net."
  }
  assert {
    condition     = opnsense_firewall_nat_port_forward.internet_grants["g3"].destination.port == "8443" && opnsense_firewall_nat_port_forward.internet_grants["g3"].target.port == "443"
    error_message = "An internet grant forwards the WAN port to the exposure's port."
  }
  assert {
    condition     = opnsense_firewall_filter.egress["e1"].filter.destination.net == "fastly_public" && opnsense_firewall_filter.egress["e1"].interface.interface == toset(["lan"])
    error_message = "Egress is from the instance's own network interface to the owner's alias."
  }
  assert {
    condition     = alltrue([for r in values(opnsense_firewall_filter.instance_grants) : startswith(r.description, "opw fleet-db ")])
    error_message = "Every rule is described as the console's."
  }
  assert {
    condition     = opnsense_firewall_nat_port_forward.internet_grants["g3"].description == "opw fleet db grant g3 agent api from the internet"
    error_message = "A port forward's description keeps to letters, digits, spaces and dots."
  }
  assert {
    condition     = opnsense_firewall_filter.egress["e2"].filter.destination.port == "8000-8010"
    error_message = "A rule's port range uses a dash."
  }
}

run "bad_alias" {
  command = plan
  variables {
    host_alias = "op-works:fleet"
  }
  expect_failures = [var.host_alias]
}

# A VM in its tenant (ACCESS-SEGMENTS, ADR 0021 section 3): grants from a tenant and its egress are the tenants'.
run "tenant" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = {
      fleet     = { interface = "opt9", alias = "opw_t_fleet", posture = "public" }
      shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "protected" }
    }
    grants = [
      { id = "g4", exposure = "postgres", from = "tenant", source = "shadetree" },
      { id = "g3", exposure = "agent-api", from = "internet", wan_port = 8443 },
    ]
  }

  assert {
    condition     = opnsense_firewall_filter.tenant_grants["g4"].interface.interface == toset(["opt10"]) && opnsense_firewall_filter.tenant_grants["g4"].filter.source.net == "opw_t_shadetree"
    error_message = "A tenant grant is on the source tenant's interface, from its /28's alias."
  }
  assert {
    condition     = opnsense_firewall_filter.egress["e1"].interface.interface == toset(["opt9"]) && opnsense_firewall_filter.egress["e1"].filter.source.net == "opw_t_fleet"
    error_message = "A VM in a tenant has its egress on the tenant's interface, from the tenant's alias."
  }
}

run "tenant_without_network_tenant" {
  command = plan
  variables {
    tenant  = "fleet"
    tenants = { fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "public" } }
  }
  expect_failures = [var.tenant]
}

run "grant_from_a_tenant_not_ready" {
  command = plan
  variables {
    grants = [{ id = "g4", exposure = "postgres", from = "tenant", source = "shadetree" }]
  }
  expect_failures = [var.tenants]
}

run "protected_tenant_takes_no_internet_grant" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = { fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "protected" } }
    grants  = [{ id = "g3", exposure = "agent-api", from = "internet", wan_port = 8443 }]
  }
  expect_failures = [var.tenants]
}

# A private tenant takes grants only from protected tenants (ADR 0024).
run "private_tenant_takes_a_protected_tenant" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = {
      fleet     = { interface = "opt9", alias = "opw_t_fleet", posture = "private" }
      shadetree = { interface = "opt10", alias = "opw_t_shadetree", posture = "protected" }
    }
    grants = [{ id = "g4", exposure = "postgres", from = "tenant", source = "shadetree" }]
  }

  assert {
    condition     = opnsense_firewall_filter.tenant_grants["g4"].interface.interface == toset(["opt10"]) && opnsense_firewall_filter.tenant_grants["g4"].filter.source.net == "opw_t_shadetree"
    error_message = "A private tenant's VM takes a grant from a protected tenant, on that tenant's interface."
  }
}

run "private_tenant_takes_no_public_tenant" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = {
      fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "private" }
      lb    = { interface = "opt11", alias = "opw_t_lb", posture = "public" }
    }
    grants = [{ id = "g4", exposure = "postgres", from = "tenant", source = "lb" }]
  }
  expect_failures = [var.tenants]
}

run "private_tenant_takes_no_private_tenant" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = {
      fleet     = { interface = "opt9", alias = "opw_t_fleet", posture = "private" }
      homealert = { interface = "opt12", alias = "opw_t_homealert", posture = "private" }
    }
    grants = [{ id = "g4", exposure = "postgres", from = "tenant", source = "homealert" }]
  }
  expect_failures = [var.tenants]
}

run "private_tenant_takes_no_legacy_network" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = { fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "private" } }
    grants  = [{ id = "g2", exposure = "agent-api", from = "network", source = "protected" }]
  }
  expect_failures = [var.tenants]
}

run "private_tenant_takes_no_legacy_vm" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = { fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "private" } }
    grants  = [{ id = "g1", exposure = "postgres", from = "instance", source = "ci", source_host = "ci-vm.hostilecity.net", source_alias = "opw_fleet_g1", source_network = "protected" }]
  }
  expect_failures = [var.tenants]
}

run "private_tenant_takes_no_internet_grant" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = { fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "private" } }
    grants  = [{ id = "g3", exposure = "agent-api", from = "internet", wan_port = 8443 }]
  }
  expect_failures = [var.tenants]
}

# Public may reach protected by grant, as before.
run "protected_tenant_takes_a_public_tenant" {
  command = plan
  variables {
    network = "tenant"
    tenant  = "fleet"
    tenants = {
      fleet = { interface = "opt9", alias = "opw_t_fleet", posture = "protected" }
      lb    = { interface = "opt11", alias = "opw_t_lb", posture = "public" }
    }
    grants = [{ id = "g4", exposure = "postgres", from = "tenant", source = "lb" }]
  }

  assert {
    condition     = opnsense_firewall_filter.tenant_grants["g4"].filter.source.net == "opw_t_lb"
    error_message = "A protected tenant's VM takes a grant from a public tenant."
  }
}
