# Remove Cloudflare Access, as the console's worker plans it (ChangeRequestWork#own_plan): the module alone (-target), when its file is gone
# and only the state has it. Against stand-in providers: nothing is reached or created.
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

# The three runs share one state. A thing that is deleted and made again has another ID.
run "there" {
  command   = apply
  state_key = "root"
}

run "removed" {
  command   = apply
  state_key = "root"

  module {
    source = "../without"
  }

  plan_options {
    target = [module.access_control_web]
  }
}

run "there_again" {
  command   = apply
  state_key = "root"

  assert {
    condition     = output.sign_in != run.there.sign_in
    error_message = "The sign-in is deleted, though no file names its module any more."
  }
  assert {
    condition     = output.record == run.there.record
    error_message = "Nothing else is, though this root no longer has it either."
  }
}
