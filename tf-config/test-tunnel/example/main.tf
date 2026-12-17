# A tunnel file as the console generates it (Generated::TunnelFile, CLOUDFLARE-TUNNEL-SERVICE), in a root of its own so
# Infra CI checks it with terraform fmt and validate. A console spec keeps instance_cloudflared.tunnel.tf equal to the
# generator's output. Never planned or applied: no backend, no provider settings.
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
