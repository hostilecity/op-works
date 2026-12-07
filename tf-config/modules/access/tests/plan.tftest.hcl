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
