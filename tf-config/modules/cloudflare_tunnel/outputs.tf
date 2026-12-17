output "tunnel_id" {
  value = cloudflare_zero_trust_tunnel_cloudflared.this.id
}

# The credentials JSON cloudflared runs the tunnel with. Sensitive: only the worker reads it, for the Ansible run that
# writes it on the instance (0600, root), and it is never logged, committed or stored by the console.
output "credential" {
  value = jsonencode({
    AccountTag   = var.account_id
    TunnelID     = cloudflare_zero_trust_tunnel_cloudflared.this.id
    TunnelSecret = random_bytes.secret.base64
  })
  sensitive = true
}
