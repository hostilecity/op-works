# A tunnel with a route in its own zone and one in another (TUNNEL-ZONES), with stand-in providers: nothing is reached or created.
mock_provider "random" {}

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

run "records" {
  command = apply

  assert {
    condition     = cloudflare_record.route_app_example_org.zone_id == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" && cloudflare_record.route_app_example_org.name == "app"
    error_message = "A route's record is in the route's own zone."
  }
  assert {
    condition     = cloudflare_record.route_app_example_org.content == "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10.cfargotunnel.com" && cloudflare_record.route_app_example_org.type == "CNAME" && cloudflare_record.route_app_example_org.proxied
    error_message = "It is a proxied CNAME to the same tunnel."
  }
  assert {
    condition     = module.tunnel_edge.tunnel_id == "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10"
    error_message = "The tunnel is the module's, as for a tunnel with one zone."
  }
}
