output "ipv4" {
  value = vsphere_virtual_machine.this.default_ip_address
}

output "dns_name" {
  value = var.dns_record ? cloudflare_record.this[0].hostname : null
}
