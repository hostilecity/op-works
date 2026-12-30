# One tenant's inbound and outbound rules in OPNsense (ACCESS-PORTS, ADR 0016 as amended): called by the network
# project's generated access_tenant_<name>.tf, one file per tenant. A VM only exposes ports (the console's database,
# ADR 0001's exception); a rule is a source and the VM ports picked for it, each a target, and only targets reach the
# firewall. modules/access stays for a legacy VM's own access_<name>.tf.
#
# Every object is named opw_... (aliases; OPNsense allows letters, digits and _ only, under 32 characters) or described
# "opw <tenant> ..." (rules), and lives in OPNsense's automation filter, so hand-made rules are never read or changed.
#
#   - Each targeted VM is a host alias of its DNS name, which OPNsense keeps resolved; each targeted port a port alias.
#   - A target of a rule from a tenant, a legacy /24 or a VM on one is a pass rule on the source's interface, to the
#     VM's host alias and the port's alias, keyed by the target's id (a migrated target keeps its old grant's id, so its
#     filter moves instead of being made again). A legacy VM source is a host alias of the target's own.
#   - The VPN is a network too, with the owner's own interface for it and no VM (ADR 0024 as amended 2026-12-30): its source is
#     that interface's net, which OPNsense takes from the addresses on it. An interface with a gateway would send the answers
#     to that gateway (reply-to), so those rules turn it off.
#   - A target of a rule from the internet (a public tenant only, ADR 0024) is a port forward on WAN from its own WAN
#     port to the VM and the port's first port, with its pass rule.
#   - An opening is a pass rule between two of the tenant's own rails (ADR 0026), from the one in front to a port exposed
#     on the one behind it.
#   - Egress is a pass rule on the tenant's interface (of the network that its rail names, ADR 0026), from its /28's alias, to an alias the owner made in OPNsense
#     (ACCESS-EGRESS); the console never creates or changes that alias.

terraform {
  required_providers {
    opnsense = {
      source = "browningluke/opnsense"
    }
  }
}

locals {
  description = "opw ${var.tenant}"
  # Every target with its rule's source, by the target's id.
  targets = merge([for r in var.rules : { for t in r.targets : t.id => merge(t, {
    rule           = r.id
    from           = r.from
    source         = r.source
    source_host    = r.source_host
    source_network = r.source_network
  }) }]...)
  internet = { for id, t in local.targets : id => t if t.from == "internet" }
  filtered = { for id, t in local.targets : id => t if t.from != "internet" }
  hosted   = { for id, t in local.targets : id => t if t.from == "instance" }
  # Every exposed port the file declares, by "<vm>/<port>".
  ports = merge([for vm, v in var.vms : { for port, p in v.ports : "${vm}/${port}" => merge(p, { vm = vm, name = port }) }]...)
  # The interface each target's traffic comes in on: its tenant's, its legacy network's, or its legacy VM's network's.
  interface = { for id, t in local.filtered : id => (
    t.from == "tenant" ? try(var.tenants[t.source].interface, "") :
    t.from == "network" ? lookup(var.interfaces, t.source, "") :
    lookup(var.interfaces, coalesce(t.source_network, "-"), "")
  ) }
  from_vpn = [for id, t in local.filtered : id if t.from == "network" && t.source == "vpn"]
  egress   = { for e in var.egress : e.id => e }
}

resource "opnsense_firewall_alias" "hosts" {
  for_each = var.vms

  name        = each.value.host_alias
  type        = "host"
  content     = [each.value.host]
  description = "${local.description} host ${each.key}"
}

resource "opnsense_firewall_alias" "ports" {
  for_each = local.ports

  name        = each.value.alias
  type        = "port"
  content     = each.value.ports
  description = "${local.description} ${each.value.vm} exposes ${each.value.name}"
}

# A legacy VM source, by its DNS name: an alias of each target's own, so a migrated grant's alias moves as it was.
resource "opnsense_firewall_alias" "sources" {
  for_each = local.hosted

  name        = each.value.source_alias
  type        = "host"
  content     = [each.value.source_host]
  description = "${local.description} rule ${each.value.rule} target ${each.key} from ${each.value.source}"
}

resource "opnsense_firewall_filter" "targets" {
  for_each = local.filtered

  description = "${local.description} rule ${each.value.rule} target ${each.key} ${each.value.vm} ${each.value.port} from ${each.value.from} ${each.value.source}"
  sequence    = var.sequence
  interface   = { interface = [local.interface[each.key]] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = local.ports["${each.value.vm}/${each.value.port}"].protocol
    # A tenant's /28 alias, a legacy network's or the VPN's interface net, or the legacy VM's own alias.
    source = { net = each.value.from == "tenant" ? try(var.tenants[each.value.source].alias, "") : (each.value.from == "network" ? local.interface[each.key] : opnsense_firewall_alias.sources[each.key].name) }
    destination = {
      net  = opnsense_firewall_alias.hosts[each.value.vm].name
      port = opnsense_firewall_alias.ports["${each.value.vm}/${each.value.port}"].name
    }
  }
  source_routing = contains(local.from_vpn, each.key) ? { disable_reply_to = true } : null
}

resource "opnsense_firewall_nat_port_forward" "internet" {
  for_each = local.internet

  # Port forward descriptions allow only letters, digits, spaces and dots (review R153-1).
  description = replace("opw ${var.tenant} rule ${each.value.rule} target ${each.key} ${each.value.vm} ${each.value.port} from the internet", "/[^a-zA-Z0-9 .]/", " ")
  sequence    = var.sequence
  interface   = [var.wan_interface]
  protocol    = lower(local.ports["${each.value.vm}/${each.value.port}"].protocol)
  destination = { net = "${var.wan_interface}ip", port = tostring(each.value.wan_port) }
  target      = { ip = opnsense_firewall_alias.hosts[each.value.vm].name, port = local.ports["${each.value.vm}/${each.value.port}"].ports[0] }
}

resource "opnsense_firewall_filter" "internet" {
  for_each = local.internet

  description = "${local.description} rule ${each.value.rule} target ${each.key} ${each.value.vm} ${each.value.port} from the internet"
  sequence    = var.sequence
  interface   = { interface = [var.wan_interface] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = local.ports["${each.value.vm}/${each.value.port}"].protocol
    destination = {
      net  = opnsense_firewall_alias.hosts[each.value.vm].name
      port = local.ports["${each.value.vm}/${each.value.port}"].ports[0]
    }
  }
}

# Between the tenant's own rails: on the interface of the one in front, from its alias, to the port that is exposed.
resource "opnsense_firewall_filter" "openings" {
  for_each = { for o in var.openings : o.id => o }

  description = "${local.description} opening ${each.key} ${each.value.vm} ${each.value.port} to ${try(var.tenants[each.value.rail].posture, "")}"
  sequence    = var.sequence
  interface   = { interface = [try(var.tenants[each.value.rail].interface, "")] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = local.ports["${each.value.vm}/${each.value.port}"].protocol
    source    = { net = try(var.tenants[each.value.rail].alias, "") }
    destination = {
      net  = opnsense_firewall_alias.hosts[each.value.vm].name
      port = opnsense_firewall_alias.ports["${each.value.vm}/${each.value.port}"].name
    }
  }
}

resource "opnsense_firewall_filter" "egress" {
  for_each = local.egress

  description = "${local.description} egress ${each.key} to ${each.value.alias}"
  sequence    = var.sequence
  interface   = { interface = [try(var.tenants[coalesce(each.value.rail, var.tenant)].interface, "")] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = each.value.protocol
    source      = { net = try(var.tenants[coalesce(each.value.rail, var.tenant)].alias, "") }
    destination = { net = each.value.alias, port = replace(each.value.ports, ":", "-") } # a rule's range is 8000-8010 (R153-2)
  }
}
