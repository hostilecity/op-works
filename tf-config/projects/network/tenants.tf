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
