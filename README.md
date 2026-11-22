# OPS WORKS

## Homelab Cloud console (planned)

A Rails console that will turn the manual steps in this README into a self-service pipeline: VMs requested through pull requests, a weekly hardened image, a service catalog, backups with an offsite copy, and fleet agents enrolled on first boot. Nothing is built yet. Start with [`docs/proposal.md`](docs/proposal.md); the requirements, decisions, mockups and backlog are in [`docs/`](docs/), and [`AGENTS.md`](AGENTS.md) describes how the work is run.

## Running Terraform

VMs live in one Terraform root per project, each with its own state (ADR 0010):

| Project | Root | VMs |
|---|---|---|
| homealert | `tf-config/projects/homealert/` | `security` |
| fleet | `tf-config/projects/fleet/` | `fleet`, `sandbox` |
| shadetree | `tf-config/projects/shadetree/` | `shadetree`, `stg-shadetree` |
| platform | `tf-config/projects/platform/` | `lb`, and the Phase 0 spike VMs when switched on |

Every VM is one file, `instance_<name>.tf`, calling the shared `tf-config/modules/vm/` (ADR 0004). `tf-config/` itself holds only Shadetree's SES and email config until it moves to the Shadetree repository (#54).

- Authenticate with google cloud

```
gcloud auth login
```

- Shared values (vSphere and Cloudflare credentials, `local_ovf_path`, zone ids) stay in `tf-config/terraform.tfvars`, ignored by git. `tf-config/bin/tf` runs a project with that file:

```
tf-config/bin/tf fleet init          # again after adding or changing a module
tf-config/bin/tf fleet plan
tf-config/bin/tf fleet apply
```

Variables a project does not declare are warnings, not errors.

- Shadetree's SES and email config, until #54:

```
terraform -chdir=tf-config init
terraform -chdir=tf-config plan
```

### Split the state per project (one time, #53)

Run once, from this branch's checkout, before any other plan. It moves each VM and its DNS record into its project's state and recreates nothing:

```
cd tf-config
bin/split-state.sh           # dry run: lists every move, pushes nothing
bin/split-state.sh --apply   # backs up every state to ~/op-works-state-backups/, moves, pushes
for p in homealert fleet shadetree platform; do bin/tf $p plan; done   # each: No changes
terraform plan               # the old root: No changes (SES and email only)
```

If anything looks wrong before the push, stop: nothing has changed yet. After the push, to go back: push `root-terraform-state.tfstate` from the backup folder to the old root with `terraform -chdir=tf-config state push -force <file>`, delete the `projects/` prefixes in the state bucket, and check out the previous commit.

---

### ISO Management

New VMs will use the Packer template in [`images/`](images/README.md) instead of these manual steps (#12). The steps below remain for the existing VMs until they are rebuilt.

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

### Resize a VM disk

Terraform only grows the *virtual* disk (`disk { size = ... }` in `tf-config/virtual_machines.tf`; vSphere can grow a disk but never shrink it). The partition and filesystem inside the guest stay the same size until you extend them, so a deploy can keep failing (e.g. `only 2977 MB free on /var/lib/docker`) after the apply.

1. Change `disk_gb` in the VM's `tf-config/projects/<project>/instance_<name>.tf`, open a PR, `tf-config/bin/tf <project> plan`, then apply.
2. Snapshot the VM in vSphere (step 4 edits the partition table of a live root disk).
3. On the VM, confirm the disk grew:
   ```
   lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS
   df -h /var/lib/docker
   ```
   If `sda` still shows the old size, rescan: `echo 1 | sudo tee /sys/class/block/sda/device/rescan`.
4. Grow the partition and filesystem. Which variant depends on `lsblk -f`:

   **A. Root is the last partition** (nothing after `sda1`):
   ```
   sudo apt-get install -y cloud-guest-utils   # provides growpart
   sudo growpart /dev/sda 1
   sudo resize2fs /dev/sda1
   ```

   **B. Swap sits after root** (Debian installer default: `sda1` root, `sda2` extended, `sda5` swap), so `growpart` can't extend root. Replace the swap partition with a swap file:
   ```
   free -h                                   # swap should be barely used; if not, stop
   sudo swapoff -a
   grep swap /etc/fstab && sudo sed -i '/swap/d' /etc/fstab
   sudo apt-get install -y parted cloud-guest-utils
   sudo parted /dev/sda rm 5                 # or: sudo sfdisk --delete /dev/sda 5 2
   sudo parted /dev/sda rm 2
   sudo growpart /dev/sda 1
   sudo resize2fs /dev/sda1
   sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
   sudo mkswap /swapfile && sudo swapon /swapfile
   echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
   cat /etc/initramfs-tools/conf.d/resume 2>/dev/null   # if it names the old swap UUID:
   sudo rm -f /etc/initramfs-tools/conf.d/resume && sudo update-initramfs -u
   ```
   Don't reboot until the last step is done.

   **C. LVM** (`lsblk` shows `lvm` under the partition):
   ```
   sudo growpart /dev/sda <partition number>
   sudo pvresize /dev/sda<partition number>
   sudo lvextend -r -l +100%FREE /dev/<vg>/<lv>
   ```
5. Check `df -h /var/lib/docker`, then re-run the deploy.

Notes:
- Nothing here stops containers or needs a reboot. The risks are memory pressure while swap is off (B; the VMs have 2 GB RAM) and a bad partition edit, which the snapshot covers.
- Do staging (`stg-shadetree-vm`) first, confirm the app is healthy, then production in a quiet period.
- VMs that already went through B have a single root partition and a swap file, so future resizes are just variant A.
- Remove the vSphere snapshot afterwards; snapshots slow the VM and hold datastore space.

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

Each Shadetree environment has its own support address and its own copy of the
`cloudflare-workers/shadetree-support-email` Worker, deployed by `tf-config/shadetree_email.tf`.
Each Worker forwards a copy to the human inbox and posts the message to that environment's app,
signed with that environment's secret (OPS-05, Shadetree ADR 0021).

| Environment | Address | Worker | Posts to |
| --- | --- | --- | --- |
| production | `support@getshadetree.com` | `shadetree-support-email-production` | `https://getshadetree.com/inbound/support_email` |
| staging | `support-staging@getshadetree.com` | `shadetree-support-email-staging` | `https://staging.getshadetree.com/inbound/support_email` |

Both addresses are on the apex, because `staging.getshadetree.com` is the tunnel's CNAME and can't
also have MX records. Their `+<token>` reply addresses reach the same Worker. privacy@, legal@, security@ and dmarc@ are forwarded to the human inbox.
The app side is described in Shadetree's `docs/runbooks/inbound-email.md`.

The Cloudflare API token (`cloudflare_api_token`) needs these permissions, in addition to DNS
on hostilecity.net:

- Account: Workers Scripts Edit, Email Routing Addresses Edit
- Zone getshadetree.com: Email Routing Rules Edit, DNS Edit, Zone Settings Edit (for the subaddressing call)

Terraform state holds `shadetree_inbound_email_secrets` and `getshadetree_human_inbox`. The GCS
backend is encrypted and access-controlled; keep it that way.

- Add to `tf-config/terraform.tfvars` (never commit it):

```
cloudflare_account_id          = "<account id>"
getshadetree_zone_id           = "<getshadetree.com zone id>"
getshadetree_human_inbox       = "<human support inbox>"
getshadetree_spf               = "v=spf1 include:_spf.mx.cloudflare.net ~all"
shadetree_inbound_email_secrets = {
  production = "<production's INBOUND_EMAIL_SECRET>"
  staging    = "<staging's INBOUND_EMAIL_SECRET>"
}
```

Generate one secret per environment, and set each one on the matching GitHub environment of
ryaan-anthony/shadetree as the secret `INBOUND_EMAIL_SECRET`:

```
openssl rand -hex 32
```

On the `staging` GitHub environment, also set the variable
`SUPPORT_EMAIL` = `support-staging@getshadetree.com`, so staging's reply addresses come back to
staging. Leave it unset on production, where the default is `support@getshadetree.com`.

**Cloudflare Access on staging:** add `/inbound/` to the staging bypass application (next to
`/webhooks/`). Otherwise the staging Worker's posts get Access's login page.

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

- Plan and apply. On the first plan, check that each support rule's `worker` action takes its
   script's name, and that the apex SPF record is only Cloudflare's include:

```
terraform -chdir=tf-config plan
terraform -chdir=tf-config apply
```

- Click the verification link Cloudflare emails to the human inbox. Forwarding fails until then.

- Check that there's exactly one SPF record, then that outgoing app email still passes DMARC:

```
dig +short TXT getshadetree.com | grep -c 'v=spf1'
```

- Test staging first. Redeploy staging, then send an email from a staging member's address to
   `support-staging@getshadetree.com`. The human inbox gets a copy, and a ticket opens on staging.
   Set `INBOUND_EMAIL_ENABLED=true` on staging, redeploy, and reply to a support email from
   staging: the reply should go to `support-staging+…@getshadetree.com` and thread into the ticket.
   Then do the same on production with `support@getshadetree.com`.

Test the Worker (Node 20+, no install):

```
cd cloudflare-workers/shadetree-support-email && node --test
```

To rotate an environment's secret, change its entry in `shadetree_inbound_email_secrets` and that
environment's `INBOUND_EMAIL_SECRET` within minutes of each other. Mail that arrives in between still reaches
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
