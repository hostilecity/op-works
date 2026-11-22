output "ipv4" {
  value = vsphere_virtual_machine.this.default_ip_address
}

output "dns_name" {
  value = cloudflare_record.this.hostname
}
