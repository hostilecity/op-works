# One instance's access policies in OPNsense (ACCESS-POLICIES, ADR 0016): what it exposes, who may reach each exposure,
# and which OPNsense aliases it may reach outbound. Called by the network project's generated access_<name>.tf files.
#
# Every object is named opw_... (aliases; OPNsense allows letters, digits and _ only, under 32 characters) or described
# "opw <name> ..." (rules), and lives in OPNsense's automation filter, so hand-made rules are never read or changed.
#
#   - The instance is a host alias of its DNS name, which OPNsense keeps resolved.
#   - Each exposure is a port alias.
#   - An instance or network grant is a pass rule on the source's network interface, to the host alias and port alias.
#   - A tenant grant (ACCESS-SEGMENTS, ADR 0021 section 3) is a pass rule on the source tenant's interface, from its
#     /28's alias. A tenant's own VMs need none: they share a VLAN.
#   - An internet grant is a port forward on WAN to the host and one port, with its pass rule.
#   - An egress grant is a pass rule on the instance's network interface, from its host alias to an alias the owner
#     made in OPNsense (ACCESS-EGRESS); the console never creates or changes that alias. For an instance in a tenant
#     (var.tenant), it's the tenant's: on its interface, from its /28's alias, since OPNsense can't tell its VMs apart.

terraform {
  required_providers {
    opnsense = {
      source = "browningluke/opnsense"
    }
  }
}

locals {
  description = "opw ${var.name}"
  # The interface a source's traffic comes in on: its network's, or its tenant's.
  instance_grants = { for g in var.grants : g.id => g if g.from == "instance" }
  network_grants  = { for g in var.grants : g.id => g if g.from == "network" }
  tenant_grants   = { for g in var.grants : g.id => g if g.from == "tenant" }
  internet_grants = { for g in var.grants : g.id => g if g.from == "internet" }
  egress          = { for e in var.egress : e.id => e }
  # Where egress goes out: the instance's network, or its tenant's interface (validated in variables.tf).
  egress_interface = var.tenant == null ? lookup(var.interfaces, var.network, "") : try(var.tenants[var.tenant].interface, "")
}

resource "opnsense_firewall_alias" "host" {
  name        = var.host_alias
  type        = "host"
  content     = [var.host]
  description = "${local.description} host"
}

resource "opnsense_firewall_alias" "ports" {
  for_each = var.exposures

  name        = each.value.alias
  type        = "port"
  content     = each.value.ports
  description = "${local.description} exposes ${each.key}"
}

# A source instance, by its DNS name: an alias of this file's own, so two files never declare one alias.
resource "opnsense_firewall_alias" "sources" {
  for_each = local.instance_grants

  name        = each.value.source_alias
  type        = "host"
  content     = [each.value.source_host]
  description = "${local.description} grant ${each.key} from ${each.value.source}"
}

resource "opnsense_firewall_filter" "instance_grants" {
  for_each = local.instance_grants

  description = "${local.description} grant ${each.key} ${each.value.exposure} from ${each.value.source}"
  sequence    = var.sequence
  interface   = { interface = [var.interfaces[each.value.source_network]] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = var.exposures[each.value.exposure].protocol
    source    = { net = opnsense_firewall_alias.sources[each.key].name }
    destination = {
      net  = opnsense_firewall_alias.host.name
      port = opnsense_firewall_alias.ports[each.value.exposure].name
    }
  }
}

resource "opnsense_firewall_filter" "network_grants" {
  for_each = local.network_grants

  description = "${local.description} grant ${each.key} ${each.value.exposure} from network ${each.value.source}"
  sequence    = var.sequence
  interface   = { interface = [var.interfaces[each.value.source]] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = var.exposures[each.value.exposure].protocol
    source    = { net = var.interfaces[each.value.source] } # the interface's net
    destination = {
      net  = opnsense_firewall_alias.host.name
      port = opnsense_firewall_alias.ports[each.value.exposure].name
    }
  }
}

resource "opnsense_firewall_filter" "tenant_grants" {
  for_each = local.tenant_grants

  description = "${local.description} grant ${each.key} ${each.value.exposure} from tenant ${each.value.source}"
  sequence    = var.sequence
  interface   = { interface = [var.tenants[each.value.source].interface] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = var.exposures[each.value.exposure].protocol
    source    = { net = var.tenants[each.value.source].alias }
    destination = {
      net  = opnsense_firewall_alias.host.name
      port = opnsense_firewall_alias.ports[each.value.exposure].name
    }
  }
}

resource "opnsense_firewall_nat_port_forward" "internet_grants" {
  for_each = local.internet_grants

  # Port forward descriptions allow only letters, digits, spaces and dots (review R153-1).
  description = replace("opw ${var.name} grant ${each.key} ${each.value.exposure} from the internet", "/[^a-zA-Z0-9 .]/", " ")
  sequence    = var.sequence
  interface   = [var.wan_interface]
  protocol    = lower(var.exposures[each.value.exposure].protocol)
  destination = { net = "${var.wan_interface}ip", port = tostring(each.value.wan_port) }
  target      = { ip = opnsense_firewall_alias.host.name, port = var.exposures[each.value.exposure].ports[0] }
}

resource "opnsense_firewall_filter" "internet_grants" {
  for_each = local.internet_grants

  description = "${local.description} grant ${each.key} ${each.value.exposure} from the internet"
  sequence    = var.sequence
  interface   = { interface = [var.wan_interface] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = var.exposures[each.value.exposure].protocol
    destination = {
      net  = opnsense_firewall_alias.host.name
      port = var.exposures[each.value.exposure].ports[0]
    }
  }
}

resource "opnsense_firewall_filter" "egress" {
  for_each = local.egress

  description = "${local.description} egress ${each.key} to ${each.value.alias}"
  sequence    = var.sequence
  interface   = { interface = [local.egress_interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = each.value.protocol
    source      = { net = var.tenant == null ? opnsense_firewall_alias.host.name : try(var.tenants[var.tenant].alias, "") }
    destination = { net = each.value.alias, port = replace(each.value.ports, ":", "-") } # a rule's range is 8000-8010 (R153-2)
  }
}
