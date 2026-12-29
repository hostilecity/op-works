# One tenant's network side in OPNsense (ACCESS-SEGMENTS, ADR 0021 section 5): its VLAN device on the posture's parent
# interface, and once its interface is assigned (var.interface, OPNsense's identifier such as opt9), Kea DHCP for its
# /28, its alias, the baseline and a block rule last. Called by the network project's tenants.tf for each entry of the
# generated tenants file. Every object is described "opw t_<name> ..." or named opw_t_<name>; the console's other rules
# and the owner's are never touched.
#
# Rules on the tenant's interface (traffic from its VMs), by sequence:
#   4100  DNS to OPNsense (the tenant's gateway)
#   4105  block the private networks, public tenants only: before anything that could let one in (RAILS-WALL, ADR 0026)
#   4108  time (NTP, and NTS-KE for Ubuntu's chrony) to the tenant's gateway
#   4110  time to anywhere but the tenants' networks and the old private one
#   4120  the baseline's other destinations (var.baseline: the fleet agent's API, mirrors kept inside, ...)
#   5000  the console's access and egress grants (modules/access), on the source's interface
#   8900  block every private range (the rest of the homelab, other tenants and the home LAN), public tenants only, so
#         the web rule after it reaches the internet and never a private network (ADR 0024)
#   8910  HTTP and HTTPS to the internet, public tenants only (ADR 0024): protected and private have no egress but the
#         console's grants (5000) and the baseline, and the final block drops the rest, private ranges included
#   9000  block anything else from the tenant
# And on each of var.management's interfaces: SSH from its network (the worker's Ansible, the runner's Kamal) into the
# tenant, whatever its posture. Today that's the legacy protected /24; when the console and runner move into tenants,
# the owner points var.management at theirs.

terraform {
  required_providers {
    opnsense = {
      source = "browningluke/opnsense"
    }
  }
}

locals {
  description = "opw ${var.name}"
  assigned    = var.interface != null
  # Only a public tenant has HTTP and HTTPS out built in (ADR 0024, amending ADR 0021 section 2), and with it the block of
  # each private range a grant doesn't open, so the web rule that follows reaches only the internet. Without the web
  # rule the block does nothing the final block (9000) doesn't, so protected and private tenants have neither.
  public  = local.assigned && var.posture == "public"
  private = local.public ? toset(["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]) : toset([])
  web     = local.public ? toset(["80", "443"]) : toset([])
  time    = local.assigned ? { ntp = { protocol = "UDP", port = "123" }, nts = { protocol = "TCP", port = "4460" } } : {}
}

resource "opnsense_interfaces_vlan" "this" {
  description = local.description
  parent      = var.parent
  tag         = var.vlan
  priority    = 0
}

resource "opnsense_kea_subnet" "this" {
  count = local.assigned ? 1 : 0

  subnet      = var.subnet
  pools       = ["${var.pool[0]}-${var.pool[1]}"]
  routers     = [var.gateway]
  dns_servers = [var.gateway]
  ntp_servers = [var.gateway]
  description = local.description

  # Off: when Kea's settings are saved, as the worker does for each new tenant, OPNsense fills in the gateway, DNS, time
  # server and domain name of every subnet that has it on, and each later plan would take them out again.
  auto_collect = false

  # Clients are matched on their MAC address alone, so a rebuilt instance (same MAC address, new client ID) keeps its
  # lease (owner, 2026-12-21, ADR 0021 section 7). The provider's default is true.
  match_client_id = false
}

# The tenant's /28, as grants and posture rules name it.
resource "opnsense_firewall_alias" "net" {
  count = local.assigned ? 1 : 0

  name        = var.alias
  type        = "network"
  content     = [var.subnet]
  description = "${local.description} network"
}

resource "opnsense_firewall_filter" "dns" {
  count = local.assigned ? 1 : 0

  description = "${local.description} dns"
  sequence    = var.sequence
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = "TCP/UDP"
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = var.gateway, port = "53" }
  }
}

# Before time, the baseline and the console's outbound rules, each of which could reach a private network. Nothing may open
# it: a private tenant takes no public one.
resource "opnsense_firewall_filter" "wall" {
  count = local.public ? 1 : 0

  description = "${local.description} block private networks"
  sequence    = var.sequence + 5
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "block"
    direction   = "in"
    protocol    = "any"
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = var.private_networks }
  }
}

resource "opnsense_firewall_filter" "time_gateway" {
  for_each = local.time

  description = "${local.description} time ${each.key} from its gateway"
  sequence    = var.sequence + 8
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = each.value.protocol
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = var.gateway, port = each.value.port }
  }
}

# Anywhere but var.tenant_networks, one alias of them all: a rule takes one destination, and one inverted rule for each
# would let the others through. The gateway is in one of them, so its own rule is made first.
resource "opnsense_firewall_filter" "time" {
  for_each   = local.time
  depends_on = [opnsense_firewall_filter.time_gateway]

  description = "${local.description} time ${each.key}"
  sequence    = var.sequence + 10
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = each.value.protocol
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = var.tenant_networks, port = each.value.port, invert = true }
  }
}

resource "opnsense_firewall_filter" "baseline" {
  for_each = local.assigned ? var.baseline : {}

  description = "${local.description} baseline ${each.key}"
  sequence    = var.sequence + 20
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = each.value.protocol
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = each.value.net, port = each.value.port }
  }
}

# Keyed by range as before, so a public tenant's three rules keep their addresses; a protected or private tenant's are
# destroyed (ADR 0024).
resource "opnsense_firewall_filter" "private" {
  for_each = local.private

  description = "${local.description} block ${each.key}"
  sequence    = 8900 # after the grants, which may reach private addresses
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "block"
    direction   = "in"
    protocol    = "any"
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = each.key }
  }
}

# Keyed by port as before, so a public tenant's two rules keep their addresses; a protected or private tenant's are
# destroyed (ADR 0024).
resource "opnsense_firewall_filter" "web" {
  for_each = local.web

  description = "${local.description} out ${each.key}"
  sequence    = 8910
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = "TCP"
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = "any", port = each.key }
  }
}

resource "opnsense_firewall_filter" "ssh_from_management" {
  for_each = local.assigned ? var.management : {}

  description = "${local.description} ssh from ${each.key}"
  sequence    = var.sequence + 30
  interface   = { interface = [each.value.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = "TCP"
    source      = { net = each.value.net }
    destination = { net = opnsense_firewall_alias.net[0].name, port = "22" }
  }
}

resource "opnsense_firewall_filter" "last" {
  count = local.assigned ? 1 : 0

  description = "${local.description} block the rest"
  sequence    = 9000
  interface   = { interface = [var.interface] }
  filter = {
    quick       = true
    action      = "block"
    direction   = "in"
    protocol    = "any"
    source      = { net = opnsense_firewall_alias.net[0].name }
    destination = { net = "any" }
  }
}
