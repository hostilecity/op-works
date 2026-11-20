# OPS WORKS

## Running Terraform

- Authenticate with google cloud

```
gcloud auth login
```

- Initialize backend

```
terraform -chdir=tf-config init
```

- Apply config

```
terraform -chdir=tf-config apply
```

---

### ISO Management

1. Download latest stable ISO here: https://www.debian.org/releases/

    - Example for [Debian 12.7](https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-12.7.0-amd64-netinst.iso)
    
2. Upload the ISO to the /images/ directory in datastore1

3. Manually provision a VM with the ISO:
    - complete installation
    - install ssh keys
    - disable password auth
    - configure sudo
    - configure hostname

4. Export OVF, NVRAM, and VMDK files 
5. Download VMware OVF Tool: https://developer.broadcom.com/tools/open-virtualization-format-ovf-tool/latest
6. Convert to OVA to be used with terraform
```
~ $ cd Downloads/VMwareOVFTool/
./ovftool ~/Downloads/vm01.ovf ~/Downloads/vm01.ova
```

---

### Install Docker

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags docker --ask-become-pass
```

### Install Postgres

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags postgres-container --ask-become-pass
```


### Setup database
```
HOMEALERT_DB_PASSWORD=yourpassword CMDB_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --tags postgres-container --ask-become-pass
```

To configure only the Fleet database:
```
CMDB_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --limit fleet --tags postgres-container --ask-become-pass
```

To configure only the Shadetree databases (production and staging use separate passwords):
```
SHADETREE_DB_PASSWORD=yourpassword SHADETREE_STAGING_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --limit shadetree --tags postgres-container --ask-become-pass
```

Use `--limit shadetree_staging` or `--limit shadetree_production` to target one environment.

---

### Shadetree support email

Email to support@getshadetree.com runs the `shadetree-support-email` Worker
(`cloudflare-workers/shadetree-support-email`, deployed by `tf-config/shadetree_email.tf`). The
Worker forwards a copy to the human inbox and posts the message, signed, to the Shadetree app
(OPS-05, Shadetree ADR 0021). privacy@, legal@, security@ and dmarc@ are forwarded to the human inbox.
The app side is described in Shadetree's `docs/runbooks/inbound-email.md`.

The Cloudflare API token (`cloudflare_api_token`) needs these permissions, in addition to DNS
on hostilecity.net:

- Account: Workers Scripts Edit, Email Routing Addresses Edit
- Zone getshadetree.com: Email Routing Rules Edit, DNS Edit, Zone Settings Edit (for the subaddressing call)

Terraform state holds `shadetree_inbound_email_secret` and `getshadetree_human_inbox`. The GCS
backend is encrypted and access-controlled; keep it that way.

- Add to `tf-config/terraform.tfvars` (never commit it):

```
cloudflare_account_id          = "<account id>"
getshadetree_zone_id           = "<getshadetree.com zone id>"
getshadetree_human_inbox       = "<human support inbox>"
getshadetree_spf               = "v=spf1 include:_spf.mx.cloudflare.net ~all"
shadetree_inbound_url          = "https://<app host>/inbound/support_email"
shadetree_inbound_email_secret = "<same value as the app's INBOUND_EMAIL_SECRET>"
```

Generate the secret once and set it on the app too:

```
openssl rand -hex 32
```

- Enable Email Routing for getshadetree.com in the dashboard (Email > Email Routing). Accept
   its MX records but **not** its SPF record: the zone must keep exactly one SPF record. Remove
   MX records from any other inbound mail host first.

- Turn on subaddressing (required: without it every emailed reply to a `support+<token>@`
   address bounces once the app's `INBOUND_EMAIL_ENABLED` is on). Provider 4.x can't set it.
   Use Email Routing > Settings > Subaddressing in the dashboard, or:

```
curl https://api.cloudflare.com/client/v4/zones/$GETSHADETREE_ZONE_ID/email/routing \
  -X PATCH -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  -d '{"support_subaddress": true}'
```

- Bring the existing SPF record under Terraform (the record id is in the dashboard or
   `GET /zones/<zone id>/dns_records?type=TXT`):

```
terraform -chdir=tf-config import 'cloudflare_record.getshadetree_spf[0]' <zone id>/<record id>
```

- Plan and apply. On the first plan, check that the `support@` rule's `worker` action takes the
   script name, and that the apex SPF record is only Cloudflare's include:

```
terraform -chdir=tf-config plan
terraform -chdir=tf-config apply
```

- Click the verification link Cloudflare emails to the human inbox. Forwarding fails until then.

- Check that there's exactly one SPF record, then that outgoing app email still passes DMARC:

```
dig +short TXT getshadetree.com | grep -c 'v=spf1'
```

- Send a test email from a member's address to support@getshadetree.com: the human inbox gets
   a copy and a ticket opens in the app. Then set `INBOUND_EMAIL_ENABLED=true` on the app.

Test the Worker (Node 20+, no install):

```
cd cloudflare-workers/shadetree-support-email && node --test
```

To rotate the secret, change `shadetree_inbound_email_secret` and the app's
`INBOUND_EMAIL_SECRET` within minutes of each other. Mail that arrives in between still reaches
the human inbox. On a proxy or tunnel in front of the app, allow request bodies of about
26 MiB on `/inbound/support_email`.

---

### Shadetree outgoing email (Amazon SES)

Shadetree (staging and production) sends email over SMTP through Amazon SES, from
`no-reply@getshadetree.com`. `tf-config/shadetree_ses.tf` manages:

- the SES domain identity `getshadetree.com`, with Easy DKIM
- a custom MAIL FROM domain, `mail.getshadetree.com`
- DMARC
- a configuration set with no open or click tracking, which sends bounces and complaints to the suppression list
- one IAM user per environment that may only send from `no-reply@getshadetree.com`

The DNS records go in the getshadetree.com zone through Cloudflare.

**AWS credentials for Terraform.** Use an IAM user or SSO role that can manage SES (`ses:*`) and IAM
users (`iam:*User*`, `iam:*AccessKey*`, `iam:*UserPolicy*`). For example:

```
aws sso login --profile hostilecity
export AWS_PROFILE=hostilecity
```

- **Optional:** add to `tf-config/terraform.tfvars`. The default region is `us-east-1`. The
  recipients are addresses SES may email while the account is in the sandbox, and each one gets a
  verification link:

```
aws_region             = "us-east-1"
ses_sandbox_recipients = ["<your test inbox>"]
```

- **If `_dmarc.getshadetree.com` already exists,** import it first:

```
terraform -chdir=tf-config import cloudflare_record.getshadetree_dmarc <zone id>/<record id>
```

- **Plan and apply.** The AWS provider is new to this config, so run `init -upgrade` once:

```
terraform -chdir=tf-config init -upgrade
terraform -chdir=tf-config plan
terraform -chdir=tf-config apply
```

- **Wait for SES to verify the domain** (DKIM). It usually takes a few minutes, and up to 72 hours.
  The console's Identities page shows getshadetree.com as **Verified**. The MAIL FROM domain shows
  **Success** once its MX record resolves.

- **Click the verification link** each sandbox recipient receives.

- **Request production access.** Go to the SES console → Account dashboard → **Request production
  access** and describe the use: transactional email for a business app (sign-up, password reset,
  quotes, invoices, receipts), with bounces and complaints suppressed automatically. Until it's
  approved, SES delivers only to verified addresses, up to 200 a day. Staging is fine in the
  sandbox. Production needs the approval before launch.

- **Put the SMTP settings in each GitHub environment** of `ryaan-anthony/shadetree`
  (`staging`, `production`):

```
terraform -chdir=tf-config output shadetree_smtp_address           # SMTP_ADDRESS (variable)
terraform -chdir=tf-config output -json shadetree_smtp_username    # SMTP_USERNAME (secret), per environment
terraform -chdir=tf-config output -json shadetree_smtp_password    # SMTP_PASSWORD (secret), per environment
```

  The other values: `SMTP_PORT` = `587` (STARTTLS) and
  `MAIL_FROM` = `Shadetree <no-reply@getshadetree.com>`. Then redeploy (Actions → Deploy → Run
  workflow).

- **Check delivery.** Sign up on staging with an allowed address, then check that the email's
  headers show `dkim=pass` for getshadetree.com, `spf=pass` for mail.getshadetree.com, and
  `dmarc=pass`:

```
dig +short TXT _dmarc.getshadetree.com
dig +short MX mail.getshadetree.com
```

**Rotating the SMTP password.** Replace that environment's key, then update the secret and
redeploy:

```
terraform -chdir=tf-config apply -replace='aws_iam_access_key.shadetree_smtp["staging"]'
```

**Things to know:**

- State holds both SMTP passwords. The GCS backend is encrypted and access-controlled.
- The SMTP password is tied to `aws_region`, so changing the region means new keys.
- Every Terraform run in `tf-config` now needs AWS credentials as well as GCP and Cloudflare.
- **Later:** tighten DMARC to `p=quarantine` once reports show only SES and Cloudflare sending
  for the domain.
