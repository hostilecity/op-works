# One Cloudflare Tunnel and a DNS record per route (CLOUDFLARE-TUNNEL-SERVICE, ADR 0004; owner, 2026-12-17). Hand-written
# and reviewed, like modules/vm; the console's generated instance_<vm>.tunnel.tf calls it in the tunnel instance's
# tenant root, with the routes' hostnames from its services file. Only the Cloudflare side is here: which instance and
# port a hostname reaches is cloudflared's local configuration, which Ansible renders from the services file.
#
# - The tunnel is locally managed (config_src "local"): Cloudflare holds no ingress rules for it.
# - Its secret is 32 random bytes, kept only in the root's state. The credential output, the credentials JSON
#   cloudflared reads, is sensitive: the worker reads it for the Ansible run that writes it on the instance, never
#   logs it, and never stores it anywhere else.
# - Each route's record is a proxied CNAME to the tunnel, keyed by hostname, so adding or removing one route never
#   touches another's. A hostname that already has a record in Cloudflare fails the apply: nothing is imported or
#   overwritten (the console refuses one before planning, too).

terraform {
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

resource "random_bytes" "secret" {
  length = 32
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "this" {
  account_id = var.account_id
  name       = var.name
  secret     = random_bytes.secret.base64
  config_src = "local"
}

# The routes' zone, looked up by name as modules/vm looks its own up: the token needs Zone Read for it.
data "cloudflare_zone" "this" {
  name = var.dns_zone
}

resource "cloudflare_record" "route" {
  for_each = var.routes

  zone_id = data.cloudflare_zone.this.id
  name    = each.key
  content = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  type    = "CNAME"
  proxied = true
  ttl     = 1
}
