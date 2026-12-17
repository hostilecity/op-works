# The module's plan with a stand-in provider: Cloudflare isn't reached (CLOUDFLARE-ACCESS-SERVICE). Addresses are
# example.com ones.
mock_provider "cloudflare" {}

variables {
  account_id = "0123456789abcdef0123456789abcdef"
  otp_idp_id = "otp-idp"
  allow_lists = {
    "owner-only" = ["owner@example.com"]
    "team"       = ["owner@example.com", "helper@example.com"]
  }
  hostnames = [
    { hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = ["/webhooks/*", "/up"] },
    { hostname = "app.shadetree.example.com", allow = "owner-only", session = "30m", bypass = [] },
    { hostname = "admin.shadetree.example.com", allow = "team", session = "168h", bypass = [] },
  ]
}

run "applications_and_policies" {
  command = plan

  assert {
    condition     = length(cloudflare_zero_trust_access_policy.allow) == 2 && cloudflare_zero_trust_access_policy.allow["owner-only"].name == "op-works: owner-only"
    error_message = "One reusable Allow policy per list in use, named op-works: <list>."
  }
  assert {
    condition     = cloudflare_zero_trust_access_policy.allow["team"].decision == "allow" && cloudflare_zero_trust_access_policy.allow["team"].application_id == null
    error_message = "A list's policy allows, and belongs to no application: it is reusable."
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_application.host) == 3
    error_message = "One self-hosted application per hostname."
  }
  assert {
    condition = alltrue([
      cloudflare_zero_trust_access_application.host["shadetree.example.com"].domain == "shadetree.example.com",
      cloudflare_zero_trust_access_application.host["shadetree.example.com"].type == "self_hosted",
      cloudflare_zero_trust_access_application.host["shadetree.example.com"].session_duration == "24h",
      cloudflare_zero_trust_access_application.host["shadetree.example.com"].allowed_idps == toset(["otp-idp"]),
      cloudflare_zero_trust_access_application.host["shadetree.example.com"].auto_redirect_to_identity,
      length(cloudflare_zero_trust_access_application.host["shadetree.example.com"].policies) == 1,
    ])
    error_message = "A hostname's application signs in by One-time PIN alone, straight to it, for its session, with one policy."
  }
  assert {
    condition     = cloudflare_zero_trust_access_application.host["admin.shadetree.example.com"].session_duration == "168h"
    error_message = "Each hostname has its own session."
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_application.bypass) == 2 && cloudflare_zero_trust_access_application.bypass["shadetree.example.com/webhooks/*"].domain == "shadetree.example.com/webhooks/*"
    error_message = "One application per bypass path, on <hostname><path>."
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_policy.bypass) == 1 && cloudflare_zero_trust_access_policy.bypass[0].decision == "bypass"
    error_message = "One shared Bypass policy while any hostname has a bypass path."
  }
}

run "no_bypass_no_bypass_policy" {
  command = plan

  variables {
    hostnames = [{ hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = [] }]
  }

  assert {
    condition     = length(cloudflare_zero_trust_access_policy.bypass) == 0 && length(cloudflare_zero_trust_access_application.bypass) == 0
    error_message = "Without bypass paths, no Bypass policy or application."
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_policy.allow) == 1
    error_message = "Only the lists in use get a policy."
  }
}

run "installed_without_hostnames" {
  command = plan

  variables {
    hostnames = []
  }

  assert {
    condition     = length(cloudflare_zero_trust_access_policy.allow) == 0 && length(cloudflare_zero_trust_access_application.host) == 0
    error_message = "Installed with no hostname yet, nothing is made in Cloudflare."
  }
}

run "bypass_of_the_whole_site" {
  command = plan

  variables {
    hostnames = [{ hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = ["/*"] }]
  }
  expect_failures = [var.hostnames]
}

run "bypass_of_the_root" {
  command = plan

  variables {
    hostnames = [{ hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = ["/"] }]
  }
  expect_failures = [var.hostnames]
}

run "bypass_of_slashes_and_stars" {
  command = plan

  variables {
    hostnames = [{ hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = ["//**"] }]
  }
  expect_failures = [var.hostnames]
}

run "bypass_of_star" {
  command = plan

  variables {
    hostnames = [{ hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = ["*"] }]
  }
  expect_failures = [var.hostnames]
}

run "unknown_session" {
  command = plan

  variables {
    hostnames = [{ hostname = "shadetree.example.com", allow = "owner-only", session = "7d", bypass = [] }]
  }
  expect_failures = [var.hostnames]
}

run "hostname_twice" {
  command = plan

  variables {
    hostnames = [
      { hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = [] },
      { hostname = "shadetree.example.com", allow = "team", session = "24h", bypass = [] },
    ]
  }
  expect_failures = [var.hostnames]
}

run "list_not_passed" {
  command = plan

  variables {
    hostnames = [{ hostname = "shadetree.example.com", allow = "nobody", session = "24h", bypass = [] }]
  }
  expect_failures = [cloudflare_zero_trust_access_policy.allow]
}

run "empty_list" {
  command = plan

  variables {
    allow_lists = { "owner-only" = [] }
    hostnames   = [{ hostname = "shadetree.example.com", allow = "owner-only", session = "24h", bypass = [] }]
  }
  expect_failures = [cloudflare_zero_trust_access_policy.allow]
}

run "no_account" {
  command = plan

  variables {
    account_id = ""
  }
  expect_failures = [var.account_id]
}
