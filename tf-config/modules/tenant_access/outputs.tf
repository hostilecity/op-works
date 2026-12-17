output "host_aliases" {
  description = "Each targeted VM's host alias in OPNsense, by name."
  value       = { for vm, a in opnsense_firewall_alias.hosts : vm => a.name }
}
