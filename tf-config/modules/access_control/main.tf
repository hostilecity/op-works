# Cloudflare Access for one instance's hostnames (CLOUDFLARE-ACCESS-SERVICE, ADR 0025), called by the console's generated
# access_control_<vm>.tf in a new tenant's root (ADR 0004):
#
# - one reusable Allow policy per allow list the hostnames use, named "op-works: <list>", including the list's email
#   addresses. They come only from var.allow_lists, which the console's worker passes at plan and apply as a sensitive
#   variable (TF_VAR_access_allow_lists): no address is in git (ADR 0025 point 2, ADR 0001's exception);
# - one reusable Bypass policy for everyone, while any hostname has a bypass path;
# - per hostname, a self-hosted Access application that signs in only by One-time PIN (var.otp_idp_id, looked up by the
#   worker, ADR 0025 point 4), straight to it, for the hostname's session, with its list's policy;
# - per bypass path, an Access application on <hostname><path> with the Bypass policy. Cloudflare applies the most
#   specific path first, so it wins over the hostname's application.
#
# Reusable policies (no application_id, listed in the application's policies) are supported by the pinned provider,
# 4.52.8 (confirmed by the build: application_id is optional in its access policy schema, and its application has
# policies). Terraform changes only what this module's state holds: an application made by hand is never touched, and
# the worker refuses a hostname that already has one (ADR 0025 point 5).

terraform {
  required_providers {
    cloudflare = {
      # As every root has it (4.52.8, pinned by each root's lock): reusable policies and the zero_trust names need 4.52.
      # The module's own terraform test, which has no lock, needs it too.
      source  = "cloudflare/cloudflare"
      version = "~> 4.52"
    }
  }
}

locals {
  hostnames = { for h in var.hostnames : h.hostname => h }
  lists     = toset([for h in var.hostnames : h.allow])
  bypasses = merge([
    for h in var.hostnames : { for path in h.bypass : "${h.hostname}${path}" => h.hostname }
  ]...)
}

resource "cloudflare_zero_trust_access_policy" "allow" {
  for_each = local.lists

  account_id = var.account_id
  name       = "op-works: ${each.key}"
  decision   = "allow"

  include {
    email = try(var.allow_lists[each.key], [])
  }

  lifecycle {
    precondition {
      condition     = length(try(var.allow_lists[each.key], [])) > 0
      error_message = "A hostname uses an allow list the console didn't pass, or one with no address: an empty list lets no one in."
    }
  }
}

resource "cloudflare_zero_trust_access_policy" "bypass" {
  count = length(local.bypasses) > 0 ? 1 : 0

  account_id = var.account_id
  name       = "op-works: bypass"
  decision   = "bypass"

  include {
    everyone = true
  }
}

resource "cloudflare_zero_trust_access_application" "host" {
  for_each = local.hostnames

  account_id                = var.account_id
  name                      = each.key
  domain                    = each.key
  type                      = "self_hosted"
  session_duration          = each.value.session
  allowed_idps              = [var.otp_idp_id]
  auto_redirect_to_identity = true
  policies                  = [cloudflare_zero_trust_access_policy.allow[each.value.allow].id]
}

resource "cloudflare_zero_trust_access_application" "bypass" {
  for_each = local.bypasses

  account_id = var.account_id
  name       = each.key
  domain     = each.key
  type       = "self_hosted"
  policies   = [cloudflare_zero_trust_access_policy.bypass[0].id]
}
