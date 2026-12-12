# Tenants' OPNsense side (ACCESS-SEGMENTS, ADR 0021 section 5): each tenant in the generated tenants file
# (tf-config/generated/tenants.tfvars) gets its VLAN device, and once the worker has assigned its interface (the file's
# interface, optN), Kea DHCP for its /28, its alias, the baseline and a block rule last (modules/tenant). The platform
# tenant is protected's existing /24 and interface (network_interfaces.protected): nothing about it is made here.
module "tenant" {
  source   = "../../modules/tenant"
  for_each = var.tenants

  name               = each.value.name
  alias              = "opw_${each.value.name}"
  parent             = each.value.parent
  vlan               = each.value.vlan
  subnet             = each.value.subnet
  gateway            = each.value.gateway
  pool               = each.value.pool
  interface          = each.value.interface
  platform_interface = lookup(var.network_interfaces, "protected", "") # refused by the module when unset
  platform_subnet    = var.platform_subnet
  baseline           = var.tenant_baseline
}
