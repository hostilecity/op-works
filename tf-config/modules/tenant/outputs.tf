output "vlan_device" {
  description = "The VLAN device OPNsense made, when the provider reads it back (0.26.0 leaves it empty: the worker looks it up by parent and tag)."
  value       = opnsense_interfaces_vlan.this.device
}
