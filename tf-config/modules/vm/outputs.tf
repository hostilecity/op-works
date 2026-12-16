output "ipv4" {
  # The VM's own address, never a Docker bridge's (VM-GUEST-ADDRESS, main.tf).
  value = local.ipv4
}

output "dns_name" {
  value = var.dns_record ? cloudflare_record.this[0].hostname : null
}
