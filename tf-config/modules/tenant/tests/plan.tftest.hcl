# The module's plan with a stand-in provider: no OPNsense is reached (ACCESS-SEGMENTS, ADR 0021 section 5, ADR 0024).
mock_provider "opnsense" {}

variables {
  name      = "t_shadetree"
  alias     = "opw_t_shadetree"
  posture   = "public"
  parent    = "igb1"
  vlan      = 2701
  subnet    = "10.27.192.0/28"
  gateway   = "10.27.192.1"
  pool      = ["10.27.192.2", "10.27.192.14"]
  interface = "opt5"
  management = {
    legacy_protected = { interface = "lan", net = "10.27.0.0/24" }
  }
  baseline = {
    fleet_agent = { net = "10.27.0.5", port = "443", protocol = "TCP" }
  }
  private_networks = "opw_private_networks"
  tenant_networks  = "opw_tenant_networks"
}

# A public tenant keeps HTTP and HTTPS out (8910), keyed by port as before, so its rules keep their state addresses.
run "public" {
  command = plan

  assert {
    condition     = toset(keys(opnsense_firewall_filter.web)) == toset(["80", "443"])
    error_message = "A public tenant has HTTP and HTTPS out, one rule per port, keyed by the port."
  }
  assert {
    condition     = tostring(opnsense_firewall_filter.web["443"].sequence) == "8910" && opnsense_firewall_filter.web["443"].filter.action == "pass" && opnsense_firewall_filter.web["443"].filter.destination.port == "443"
    error_message = "The web rule passes the port to anywhere at 8910, after the block of every private range (8900)."
  }
  assert {
    condition     = opnsense_firewall_filter.web["80"].interface.interface == toset(["opt5"]) && opnsense_firewall_filter.web["80"].filter.source.net == "opw_t_shadetree"
    error_message = "The web rule is on the tenant's interface, from its /28's alias."
  }
  assert {
    condition     = toset(keys(opnsense_firewall_filter.private)) == toset(["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]) && tostring(opnsense_firewall_filter.private["10.0.0.0/8"].sequence) == "8900" && opnsense_firewall_filter.private["10.0.0.0/8"].filter.action == "block"
    error_message = "A public tenant blocks every private range at 8900, keyed by the range, so its web rule reaches only the internet."
  }
  assert {
    condition     = length(opnsense_firewall_filter.dns) == 1 && length(opnsense_firewall_filter.time) == 2 && length(opnsense_firewall_filter.last) == 1
    error_message = "DNS, time and the final block are every tenant's."
  }
}

# Protected and private: egress is the console's grants and the baseline only; no web rule and no private-range block,
# which only kept the web rule off private networks: the final block drops the rest (ADR 0024).
run "protected" {
  command = plan
  variables {
    posture = "protected"
  }

  assert {
    condition     = length(opnsense_firewall_filter.web) == 0 && length(opnsense_firewall_filter.private) == 0
    error_message = "A protected tenant has no HTTP or HTTPS out built in, and no private-range block."
  }
  assert {
    condition     = length(opnsense_firewall_filter.dns) == 1 && length(opnsense_firewall_filter.time) == 2 && length(opnsense_firewall_filter.baseline) == 1 && length(opnsense_firewall_filter.last) == 1
    error_message = "A protected tenant keeps DNS, time, the baseline and the final block."
  }
  assert {
    condition     = opnsense_firewall_filter.ssh_from_management["legacy_protected"].interface.interface == toset(["lan"]) && opnsense_firewall_filter.ssh_from_management["legacy_protected"].filter.destination.port == "22"
    error_message = "A protected tenant keeps SSH from the management network."
  }
}

run "private" {
  command = plan
  variables {
    posture = "private"
  }

  assert {
    condition     = length(opnsense_firewall_filter.web) == 0 && length(opnsense_firewall_filter.private) == 0
    error_message = "A private tenant has no HTTP or HTTPS out built in, and no private-range block."
  }
  assert {
    condition     = length(opnsense_firewall_filter.dns) == 1 && length(opnsense_firewall_filter.time) == 2 && length(opnsense_firewall_filter.baseline) == 1 && length(opnsense_firewall_filter.last) == 1 && length(opnsense_firewall_filter.ssh_from_management) == 1
    error_message = "A private tenant keeps DNS, time, the baseline, management SSH and the final block."
  }
}

# RAILS-WALL (ADR 0026 section 4): a public tenant never reaches a private network, whatever comes later lets it.
run "wall" {
  command = plan

  assert {
    condition     = length(opnsense_firewall_filter.wall) == 1 && opnsense_firewall_filter.wall[0].filter.action == "block" && opnsense_firewall_filter.wall[0].filter.protocol == "any" && opnsense_firewall_filter.wall[0].filter.destination.net == "opw_private_networks" && coalesce(opnsense_firewall_filter.wall[0].filter.destination.port, "any") == "any"
    error_message = "A public tenant is blocked from the private networks, on every port."
  }
  assert {
    condition     = opnsense_firewall_filter.wall[0].interface.interface == toset(["opt5"]) && opnsense_firewall_filter.wall[0].filter.source.net == "opw_t_shadetree"
    error_message = "The block is on the tenant's interface, from its /28's alias."
  }
  assert {
    condition = (
      tonumber(opnsense_firewall_filter.dns[0].sequence) < tonumber(opnsense_firewall_filter.wall[0].sequence)
      && alltrue([for rule in concat(values(opnsense_firewall_filter.time_gateway), values(opnsense_firewall_filter.time), values(opnsense_firewall_filter.baseline)) : tonumber(opnsense_firewall_filter.wall[0].sequence) < tonumber(rule.sequence) && tonumber(rule.sequence) < 5000])
    )
    error_message = "The block comes after DNS, and before time, the baseline and the console's own rules (5000)."
  }
}

run "wall_public_only" {
  command = plan
  variables {
    posture = "protected"
  }

  assert {
    condition     = length(opnsense_firewall_filter.wall) == 0
    error_message = "A protected tenant may reach private ones: its rules say where."
  }
}

run "wall_not_private" {
  command = plan
  variables {
    posture = "private"
  }

  assert {
    condition     = length(opnsense_firewall_filter.wall) == 0 && length(opnsense_firewall_filter.time_gateway) == 2 && alltrue([for rule in values(opnsense_firewall_filter.time) : rule.filter.destination.invert])
    error_message = "A private tenant has no block of its own networks, and time as every tenant has it."
  }
}

# Time goes to the gateway, and to anywhere that is no tenant's: without that, its ports are open between tenants.
run "time" {
  command = plan

  assert {
    condition     = { for key, rule in opnsense_firewall_filter.time_gateway : key => "${rule.filter.action} ${rule.filter.protocol} ${rule.filter.destination.net} ${rule.filter.destination.port}" } == { ntp = "pass UDP 10.27.192.1 123", nts = "pass TCP 10.27.192.1 4460" }
    error_message = "Time to the tenant's own gateway passes."
  }
  assert {
    condition     = { for key, rule in opnsense_firewall_filter.time : key => "${rule.filter.action} ${rule.filter.protocol} ${rule.filter.destination.net} ${rule.filter.destination.port} ${rule.filter.destination.invert}" } == { ntp = "pass UDP opw_tenant_networks 123 true", nts = "pass TCP opw_tenant_networks 4460 true" }
    error_message = "Time elsewhere passes to anything but the tenants' networks, by one inverted alias of them all."
  }
  assert {
    condition     = alltrue([for key, rule in opnsense_firewall_filter.time : tonumber(opnsense_firewall_filter.time_gateway[key].sequence) < tonumber(rule.sequence) && tostring(rule.sequence) == "4110"])
    error_message = "The gateway's rule comes first, and the other stays where it was."
  }
}

# Kea matches a tenant's clients on their MAC address alone (KEA-MATCH-MAC, ADR 0021 section 7); the provider's default
# is client ID first, and a rebuilt instance has a new one.
# auto_collect is on by default too, and OPNsense then writes options of its own over the module's.
run "dhcp" {
  command = plan

  assert {
    condition     = length(opnsense_kea_subnet.this) == 1 && opnsense_kea_subnet.this[0].match_client_id == false
    error_message = "A tenant's Kea subnet has client-ID matching off, so a rebuilt instance keeps its lease."
  }
  assert {
    condition     = opnsense_kea_subnet.this[0].auto_collect == false
    error_message = "OPNsense fills in no option of a tenant's Kea subnet by itself: every later plan would show it."
  }
  assert {
    condition     = opnsense_kea_subnet.this[0].routers == toset(["10.27.192.1"]) && opnsense_kea_subnet.this[0].dns_servers == toset(["10.27.192.1"]) && opnsense_kea_subnet.this[0].ntp_servers == toset(["10.27.192.1"])
    error_message = "With auto_collect off, the gateway, DNS and time server clients get are the ones written here: the tenant's gateway."
  }
}

# Before the worker assigns its interface, a tenant is its VLAN device alone, whatever its posture.
run "not_assigned" {
  command = plan
  variables {
    interface = null
  }

  assert {
    condition     = length(opnsense_firewall_filter.web) == 0 && length(opnsense_firewall_filter.private) == 0 && length(opnsense_firewall_filter.dns) == 0 && length(opnsense_firewall_filter.wall) == 0 && length(opnsense_firewall_filter.time_gateway) == 0 && length(opnsense_kea_subnet.this) == 0
    error_message = "An unassigned tenant has no rules yet."
  }
}

run "bad_posture" {
  command = plan
  variables {
    posture = "dmz"
  }
  expect_failures = [var.posture]
}
