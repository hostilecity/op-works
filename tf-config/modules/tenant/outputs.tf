output "interface" {
  description = "Its OPNsense interface (optN) once assigned, else null: where grants from it and its egress go (modules/access)."
  value       = local.assigned ? var.interface : null
}

output "alias" {
  description = "Its /28's alias once assigned, else null: the source of grants from it and of its egress (modules/access)."
  value       = one(opnsense_firewall_alias.net[*].name)
}

output "vlan_device" {
  description = "The VLAN device OPNsense made, when the provider reads it back (0.26.0 leaves it empty: the worker looks it up by parent and tag)."
  value       = opnsense_interfaces_vlan.this.device
}
