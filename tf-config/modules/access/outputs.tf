output "host_alias" {
  description = "The instance's host alias in OPNsense."
  value       = opnsense_firewall_alias.host.name
}
