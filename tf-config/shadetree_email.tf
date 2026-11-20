# Shadetree support email (OPS-05, Shadetree ADR 0021), zone getshadetree.com.
#
# support@ (and support+<token>@ once subaddressing is on) runs the shadetree-support-email
# Worker: it forwards a copy to the human inbox and posts the raw message, signed, to the app.
# privacy@, legal@, security@ and dmarc@ (DMARC reports) are forwarded straight to the human inbox.
#
# Manual, once (README "Shadetree support email"): enable Email Routing for the zone in the
# dashboard (it adds and locks the MX records; don't add its SPF record, see getshadetree_spf
# below), and turn on subaddressing. Provider 4.x can do neither without side effects:
# cloudflare_email_routing_settings enables routing through the API call that adds Cloudflare's
# own SPF record (a second SPF record breaks outgoing DMARC), and has no subaddressing setting.
#
# State holds inbound_email_secret and getshadetree_human_inbox (GCS backend, encrypted).

resource "cloudflare_workers_script" "shadetree_support_email" {
  account_id         = var.cloudflare_account_id
  name               = "shadetree-support-email"
  content            = file("${path.module}/../cloudflare-workers/shadetree-support-email/src/worker.js")
  module             = true
  compatibility_date = "2026-11-01"

  plain_text_binding {
    name = "APP_INBOUND_URL"
    text = var.shadetree_inbound_url
  }

  secret_text_binding {
    name = "HUMAN_INBOX"
    text = var.getshadetree_human_inbox
  }

  secret_text_binding {
    name = "INBOUND_EMAIL_SECRET"
    text = var.shadetree_inbound_email_secret
  }
}

# Cloudflare emails this address a verification link when it's created; forwarding (from the
# rules below and from the Worker) only works once it's been clicked.
resource "cloudflare_email_routing_address" "getshadetree_human_inbox" {
  account_id = var.cloudflare_account_id
  email      = var.getshadetree_human_inbox
}

resource "cloudflare_email_routing_rule" "getshadetree_support" {
  zone_id  = var.getshadetree_zone_id
  name     = "support@ to the shadetree-support-email Worker"
  enabled  = true
  priority = 0

  matcher {
    type  = "literal"
    field = "to"
    value = "support@getshadetree.com"
  }

  action {
    type  = "worker"
    value = [cloudflare_workers_script.shadetree_support_email.name]
  }
}

resource "cloudflare_email_routing_rule" "getshadetree_forward" {
  for_each = toset(["privacy", "legal", "security", "dmarc"])
  zone_id  = var.getshadetree_zone_id
  name     = "${each.value}@ to the human inbox"
  enabled  = true
  priority = 10

  matcher {
    type  = "literal"
    field = "to"
    value = "${each.value}@getshadetree.com"
  }

  action {
    type  = "forward"
    value = [cloudflare_email_routing_address.getshadetree_human_inbox.email]
  }
}

# The zone's ONE apex SPF record, for Cloudflare Email Routing. Outgoing mail (Amazon SES,
# shadetree_ses.tf) uses the mail.getshadetree.com MAIL FROM domain with its own SPF record, so the
# apex needs no SES include. Import an existing apex SPF record before the first apply (README).
resource "cloudflare_record" "getshadetree_spf" {
  count   = var.getshadetree_spf == null ? 0 : 1
  zone_id = var.getshadetree_zone_id
  name    = "getshadetree.com"
  content = var.getshadetree_spf
  type    = "TXT"
  ttl     = 3600
}
