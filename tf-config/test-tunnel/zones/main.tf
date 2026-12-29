# A tunnel file with a route in a zone of its own (Generated::TunnelFile, TUNNEL-ZONES), in a root of its own so
# Infra CI checks it with terraform fmt, validate and test. A console spec keeps instance_edge.tunnel.tf equal to the
# generator's output. Tested with stand-in providers only: no backend, no provider settings.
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
