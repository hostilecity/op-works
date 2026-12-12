# ACCESS-SEGMENTS-SPIKE (ADR 0021, OQ-15), runbook steps 4, 6 and 8 on OPNsense: the scratch tenants' VLAN devices on igb1,
# then, once each is assigned (step 5 gives its identifier, optN), Kea DHCPv4 for its /28 and the spike's rules. A
# throwaway root with local state (docs/runbooks/tenant-spike.md), with the spike's own API key; never the network
# project's state, and everything named or described "spike".
#
# Two stages, by var.assigned: empty, it makes only the VLAN devices; with each tenant's optN, it adds Kea and rules.

terraform {
  required_providers {
    opnsense = {
      source  = "browningluke/opnsense"
      version = "= 0.26.0" # as tf-config/projects/network
    }
  }
}

provider "opnsense" {
  uri            = var.opnsense_url
  api_key        = var.opnsense_api_key
  api_secret     = var.opnsense_api_secret
  allow_insecure = var.allow_insecure
}

locals {
  # Each scratch tenant: its VLAN (from the protected tenant range, 2701-2799), its /28 (from the protected tenant block,
  # 10.27.192.0/20, clear of hand-made 10.27.N.0/24 networks such as the cameras' and wifi's), its gateway (the first
  # address) and the DHCP pool (the 13 after it, up to the last usable address). Both ranges are a proposal to ADR 0021 the spike tests.
  tenants = {
    t_scratch1 = { vlan = 2701, net = "10.27.192.0/28", gateway = "10.27.192.1", pool = "10.27.192.2-10.27.192.14" }
    t_scratch2 = { vlan = 2702, net = "10.27.192.16/28", gateway = "10.27.192.17", pool = "10.27.192.18-10.27.192.30" }
  }

  assigned = { for name, t in local.tenants : name => merge(t, { interface = var.assigned[name] }) if contains(keys(var.assigned), name) }
  other    = { t_scratch1 = "t_scratch2", t_scratch2 = "t_scratch1" }
}

# Step 4: the VLAN devices, tagged on the uplink's parent.
resource "opnsense_interfaces_vlan" "tenant" {
  for_each = local.tenants

  description = "spike ${each.key}"
  parent      = var.parent_interface
  tag         = each.value.vlan
  priority    = 0
}

# Step 6: Kea DHCPv4 on each assigned scratch interface only; ISC keeps the legacy ones. Kea itself (enabled, and the
# interfaces it listens on) is set by kea-enable.sh or by hand: the provider has no resource for Kea's settings.
resource "opnsense_kea_subnet" "tenant" {
  for_each = local.assigned

  subnet      = each.value.net
  pools       = [each.value.pool]
  routers     = [each.value.gateway]
  dns_servers = [each.value.gateway]
  description = "spike ${each.key}"
}

# Step 8's rules, on each scratch interface, in this order:
#   1. DNS to OPNsense itself.
#   2. Only when var.grant_b_to_a: SSH from t_scratch2 to t_scratch1's first VM, the pass rule the isolation check adds.
#   3. Block the other scratch tenant.
#   4. Block every private range: the rest of the homelab (Protected Network, the ESXi host client, OPNsense's GUI on
#      its other addresses, lb, the console) and the home LAN. The web rule below passes the internet only.
#   5. HTTP and HTTPS out, for the package mirrors.
# Anything else hits OPNsense's default deny. Traffic inside one tenant never reaches OPNsense.
resource "opnsense_firewall_filter" "dns" {
  for_each = local.assigned

  description = "spike ${each.key} dns"
  sequence    = 10
  interface   = { interface = [each.value.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = "TCP/UDP"
    source      = { net = each.value.net }
    destination = { net = each.value.gateway, port = "53" }
  }
}

resource "opnsense_firewall_filter" "grant" {
  for_each = var.grant_b_to_a && contains(keys(local.assigned), "t_scratch2") ? { t_scratch2 = local.assigned.t_scratch2 } : {}

  description = "spike grant t_scratch2 to ${var.grant_target} ssh"
  sequence    = 20
  interface   = { interface = [each.value.interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = "TCP"
    source      = { net = each.value.net }
    destination = { net = var.grant_target, port = "22" }
  }
}

resource "opnsense_firewall_filter" "isolate" {
  for_each = local.assigned

  description = "spike ${each.key} block ${local.other[each.key]}"
  sequence    = 30
  interface   = { interface = [each.value.interface] }
  filter = {
    quick       = true
    action      = "block"
    direction   = "in"
    protocol    = "any"
    source      = { net = each.value.net }
    destination = { net = local.tenants[local.other[each.key]].net }
  }
}

resource "opnsense_firewall_filter" "internal" {
  for_each = { for pair in setproduct(keys(local.assigned), ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]) : "${pair[0]} ${pair[1]}" => { tenant = pair[0], net = pair[1] } }

  description = "spike ${each.value.tenant} block ${each.value.net}"
  sequence    = 35
  interface   = { interface = [local.assigned[each.value.tenant].interface] }
  filter = {
    quick       = true
    action      = "block"
    direction   = "in"
    protocol    = "any"
    source      = { net = local.assigned[each.value.tenant].net }
    destination = { net = each.value.net }
  }
}

resource "opnsense_firewall_filter" "web" {
  for_each = { for pair in setproduct(keys(local.assigned), ["80", "443"]) : "${pair[0]}-${pair[1]}" => { tenant = pair[0], port = pair[1] } }

  description = "spike ${each.value.tenant} out ${each.value.port}"
  sequence    = 40
  interface   = { interface = [local.assigned[each.value.tenant].interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = "TCP"
    source      = { net = local.assigned[each.value.tenant].net }
    destination = { net = "any", port = each.value.port }
  }
}

# So the checks can reach the scratch VMs: SSH from the platform tenant's /24 (the console VM is the jump host) to both.
resource "opnsense_firewall_filter" "ssh_from_platform" {
  for_each = local.assigned

  description = "spike ssh from platform to ${each.key}"
  sequence    = 50
  interface   = { interface = [var.protected_interface] }
  filter = {
    quick       = true
    action      = "pass"
    direction   = "in"
    protocol    = "TCP"
    source      = { net = "10.27.0.0/24" }
    destination = { net = each.value.net, port = "22" }
  }
}

output "vlan_devices" {
  description = "Step 5 assigns these devices."
  value       = { for name, v in opnsense_interfaces_vlan.tenant : name => v.device }
}
