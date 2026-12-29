# Tenants' OPNsense side (ACCESS-SEGMENTS, ADR 0021 section 5): each tenant in the generated tenants file
# (tf-config/generated/tenants.tfvars) gets its VLAN device, and once the worker has assigned its interface (the file's
# interface, optN), Kea DHCP for its /28, its alias, the baseline, HTTP and HTTPS out for a public tenant only
# (ADR 0024) and a block rule last (modules/tenant). An entry is one of a tenant's networks (ADR 0026), and its key is
# what the state calls it: it never changes. The legacy /24s and their interfaces are never made or changed here.
module "tenant" {
  source   = "../../modules/tenant"
  for_each = var.tenants

  name       = each.value.name
  alias      = coalesce(each.value.alias, "opw_${each.value.name}")
  posture    = each.value.posture
  parent     = each.value.parent
  vlan       = each.value.vlan
  subnet     = each.value.subnet
  gateway    = each.value.gateway
  pool       = each.value.pool
  interface  = each.value.interface
  management = var.tenant_management
  baseline   = var.tenant_baseline

  private_networks = opnsense_firewall_alias.private_networks.name
  tenant_networks  = opnsense_firewall_alias.tenant_networks.name
}

# Where tenants' networks come from, each posture's pool in console/config/console.yml, and the old private network, which
# is no tenant's (RAILS-WALL, ADR 0026 section 4). console/spec/config/network_pools_spec.rb holds them equal.
locals {
  tenant_pools = {
    public    = "10.28.192.0/20"
    protected = "10.27.192.0/20"
    private   = "10.29.192.0/20"
  }
  old_private_network = "10.29.0.0/24"
}

# create_before_destroy: should they go again, the rules that use them are changed first. OPNsense refuses to delete an
# alias in use.
resource "opnsense_firewall_alias" "private_networks" {
  name        = "opw_private_networks"
  type        = "network"
  content     = [local.tenant_pools.private, local.old_private_network]
  description = "opw private networks"

  lifecycle {
    create_before_destroy = true
  }
}

resource "opnsense_firewall_alias" "tenant_networks" {
  name        = "opw_tenant_networks"
  type        = "network"
  content     = concat(values(local.tenant_pools), [local.old_private_network])
  description = "opw tenants' networks and the old private one"

  lifecycle {
    create_before_destroy = true
  }
}

# What access files need of each ready tenant (ADR 0021 section 3): its interface, where a grant from it and its
# egress go, its /28's alias, their source, and its posture, which limits the grants into it. Only tenants whose
# interface is assigned. Read from modules/tenant's outputs, so access rules depend on the tenant's own objects.
locals {
  tenant_access = {
    for project, t in module.tenant : project => { interface = t.interface, alias = t.alias, posture = var.tenants[project].posture }
    if var.tenants[project].interface != null
  }
}
