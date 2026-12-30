# The order in which the console's worker brings an app online (Runs::SignInWork), against stand-in providers: nothing is reached or created.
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

variables {
  cloudflare_account_id = "0123456789abcdef0123456789abcdef"
  access_otp_idp_id     = "otp-idp"
  access_allow_lists    = { "owner-only" = ["jane@example.com"] }
}

# Each run gives the hostname's record an ID of its own, so the record says which of the two made it.
run "sign_in" {
  command = apply

  plan_options {
    target = [module.access_control_web]
  }

  override_resource {
    target = cloudflare_record.route_shop_example_org
    values = {
      id = "made with the sign-in"
    }
  }

  assert {
    condition     = output.sign_in != ""
    error_message = "The sign-in's module is applied by itself."
  }
}

run "hostname" {
  command = apply

  override_resource {
    target = cloudflare_record.route_shop_example_org
    values = {
      id = "made after the sign-in"
    }
  }

  assert {
    condition     = output.record == "made after the sign-in"
    error_message = "The hostname's record is made only once the sign-in is there."
  }
  assert {
    condition     = output.sign_in == run.sign_in.sign_in
    error_message = "The second apply leaves the sign-in as it is."
  }
}
