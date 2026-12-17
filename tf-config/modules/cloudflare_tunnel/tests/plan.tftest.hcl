# The tunnel and its routes' records with stand-in providers (CLOUDFLARE-TUNNEL-SERVICE): neither Cloudflare nor the
# random provider's real resources are reached, and nothing is created.
mock_provider "random" {
  mock_resource "random_bytes" {
    defaults = {
      base64 = "c2VjcmV0LXNlY3JldC1zZWNyZXQtc2VjcmV0LXNlY3I="
    }
  }
}

mock_provider "cloudflare" {
  mock_data "cloudflare_zone" {
    defaults = {
      id = "0123456789abcdef0123456789abcdef"
    }
  }
  mock_resource "cloudflare_zero_trust_tunnel_cloudflared" {
    defaults = {
      id = "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10"
    }
  }
}

variables {
  account_id = "fedcba9876543210fedcba9876543210"
  name       = "apps"
  dns_zone   = "hostilecity.net"
  routes     = ["shadetree.hostilecity.net", "fleet.hostilecity.net"]
}

run "tunnel" {
  command = plan

  assert {
    condition     = cloudflare_zero_trust_tunnel_cloudflared.this.config_src == "local"
    error_message = "The tunnel is locally managed: its ingress is cloudflared's configuration, not Cloudflare's."
  }
  assert {
    condition     = cloudflare_zero_trust_tunnel_cloudflared.this.account_id == "fedcba9876543210fedcba9876543210" && cloudflare_zero_trust_tunnel_cloudflared.this.name == "apps"
    error_message = "The tunnel is named as the install says, in the account the check recorded."
  }
  assert {
    condition     = random_bytes.secret.length == 32
    error_message = "The tunnel's secret is 32 random bytes."
  }
  assert {
    condition     = data.cloudflare_zone.this.name == "hostilecity.net"
    error_message = "The routes' zone is looked up by name."
  }
}

run "records" {
  command = apply

  assert {
    condition     = toset(keys(cloudflare_record.route)) == toset(["shadetree.hostilecity.net", "fleet.hostilecity.net"])
    error_message = "One record per route, keyed by its hostname."
  }
  assert {
    condition     = alltrue([for record in cloudflare_record.route : record.type == "CNAME" && record.proxied && record.zone_id == "0123456789abcdef0123456789abcdef"])
    error_message = "Each route's record is a proxied CNAME in the zone found by name."
  }
  assert {
    condition     = cloudflare_record.route["fleet.hostilecity.net"].content == "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10.cfargotunnel.com"
    error_message = "Each record points at the tunnel."
  }
  assert {
    condition     = jsondecode(nonsensitive(output.credential)) == { AccountTag = "fedcba9876543210fedcba9876543210", TunnelID = "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10", TunnelSecret = "c2VjcmV0LXNlY3JldC1zZWNyZXQtc2VjcmV0LXNlY3I=" }
    error_message = "The credential is the credentials JSON cloudflared reads: account tag, tunnel ID and secret."
  }
  assert {
    condition     = output.tunnel_id == "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10"
    error_message = "The tunnel's ID is an output."
  }
}

run "no_routes" {
  command = plan

  variables {
    routes = []
  }

  assert {
    condition     = length(cloudflare_record.route) == 0
    error_message = "An install has the tunnel and no records."
  }
}

run "route_outside_zone" {
  command = plan

  variables {
    routes = ["shadetree.example.org"]
  }

  expect_failures = [var.routes]
}

run "wildcard_route" {
  command = plan

  variables {
    routes = ["*.hostilecity.net"]
  }

  expect_failures = [var.routes]
}
