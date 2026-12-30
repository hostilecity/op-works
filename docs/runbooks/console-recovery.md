# Get the console back

For when the console's instance or its database is lost. You work from your laptop, with this repository and your password manager. You never need the console. **Your other instances keep running meanwhile:** take your time.

> **Nobody has tried this runbook** (#174). [What only a rehearsal can prove](#what-only-a-rehearsal-can-prove) lists it part by part. Stop at any check that fails.

**Which part?**

- The instance is gone, or doesn't start: **[A](#a-the-instance-is-lost)**. Allow two hours, or three if you must build an image.
- The instance runs, but its database is damaged or gone: **[B](#b-only-the-database-is-lost)**. Allow half an hour.
- The page doesn't load, but both may be fine: on the instance, `docker ps` should list `postgres`, `kamal-proxy`, a web and a worker container. If one stopped, `docker start` it. If all run, look at cloudflared on lb. Nothing here is needed yet.

**Not covered:** losing the ESXi host, OPNsense or lb. lb carries both the tunnel and Deploy's runner. Without it, step 7 waits forever and the console has no page.

## Before a disaster

All of this must be true **before** you need it. Without the first two, the console's records can't come back. Without the third, they come back but open no credential.

| Must be true | Check |
|---|---|
| **The console's database is backed up.** On 2026-12-24 it isn't: its services file on main has no backup | On its **PostgreSQL** tab, **Backups**, **Edit settings**: pg_dump, daily, database `console_production`. Then `gcloud storage ls gs://BUCKET/pgdump/daily/console/console_production/` lists one from last night |
| **The age identity is saved** | It opens last night's dump (step 6.1) |
| **The credentials key pair is saved** | Both halves are in your password manager |
| **The tidy change of the console's move is applied.** On 2026-12-24 it isn't (#517 was closed). Until it is, step 3.2 removes its file | `ls tf-config/tenants/op-works/import_console.tf` finds nothing. If it's there: [move-console-to-tenant.md](move-console-to-tenant.md), step 13 |
| **An image is on your laptop**, newer than the last big change to `images/` | `shasum -a 256 -c VERSION.ova.sha256` says OK. Copy one after each image you promote, below |
| **The console's address is reserved** | OPNsense, **Services → Kea DHCP → Kea DHCPv4**, Reservations: `10.27.192.19` |
| **Your laptop has the tools:** Terraform 1.17.3, Packer 1.10 or newer, Ansible, age and gcloud | `terraform version; packer version; ansible --version; age --version; gcloud --version` |
| **Google is signed in,** for gcloud (`gcloud auth login`) and for Terraform's state (`gcloud auth application-default login`) | `gcloud storage ls gs://tf-state-hostilecity/tenants/` lists `op-works`, and the next row works |
| **Your laptop can run Terraform**, with its credentials in `tf-config/terraform.tfvars` | `tf-config/bin/tf tenants/op-works init -input=false`, then `plan`: "No changes." So does `network` |
| **Your laptop reaches the console's tenant** | With the VPN on, `ssh engineer@console-vm.hostilecity.net true` prints no error |
| **Deploy's runner is on** | GitHub, **Settings, Actions, Runners**: it shows Idle |

**Until the backup is on, take one by hand,** after each day you change something. It holds the console's records: keep it as safe as a key.

```sh
mkdir -p ~/console-backup; chmod 700 ~/console-backup
ssh engineer@console-vm.hostilecity.net 'docker exec -u postgres postgres pg_dump -Fc console_production' > ~/console-backup/console-$(date +%F).dump
ls -lh ~/console-backup
```

The file is a few MB, not 0. Step 6.2 restores it as it is.

**Copy the image,** with its name from **Images**:

```sh
cd ~/console-backup
V=debian13-2026-w52
ssh engineer@console-vm.hostilecity.net "docker exec \$(docker ps -qf label=role=worker | head -1) cat /rails/storage/images/$V/$V.ova" > $V.ova
shasum -a 256 $V.ova | tee $V.ova.sha256
cd -
```

**You see** the same sum as **OVA SHA-256** on the image's page.

### What to have in your password manager

Names only. GitHub never shows a secret again, so its copy can deploy but you can't read it.

| Name | If it's lost |
|---|---|
| The age identity (`AGE-SECRET-KEY-1...`) | No backup can be opened. [The records are gone](#no-backup) |
| `CREDENTIALS_PRIVATE_KEY`, `CREDENTIALS_PUBLIC_KEY` | You type every integration's credential and service secret again |
| `DATABASE_PASSWORD` (Ansible calls it `CONSOLE_DB_PASSWORD`) | Choose a new one, and set it in GitHub too, before step 5 |
| `SECOND_FACTOR_KEY` | Reset each operator's authenticator: `bin/rails second_factor:reset EMAIL=...` in the web container |
| `SSH_PRIVATE_KEY`, Deploy's | Make a new pair, and set it in GitHub |
| `SECRET_KEY_BASE`, `DEPLOY_TOKEN` | Make new ones. Everyone signs in again |
| `TLS_CERT`, `TLS_KEY` | Make a new Origin CA certificate in Cloudflare for `console-vm.hostilecity.net` |
| `GOOGLE_CLIENT_SECRET`, `SMTP_PASSWORD`, `SENTRY_DSN` | Make or read them again at Google, the mail provider and Sentry |
| Your own SSH key (`op-works-admin` in `tf-config/generated/ssh_keys.tfvars`) | Put another in its place [before step 3](#your-own-key-is-lost) |
| ESXi's user and password, Cloudflare's token, OPNsense's API key: `tf-config/terraform.tfvars` | Make new ones there |
| Your logins: Google (the state and Backup buckets), GitHub, Cloudflare, OPNsense with its TOTP, the VPN | Each one's own recovery codes |

The worker's SSH key, the GitHub App's key and the other integrations' credentials are in the console's database, sealed. They come back with the backup and `CREDENTIALS_PRIVATE_KEY`.

### What isn't lost with the console

- **Terraform's state:** in the bucket `tf-state-hostilecity`, the console's under `tenants/op-works`.
- **The tenant:** its network, address range and rules are in OPNsense and ESXi, and on main.
- **The console's own container images,** at GitHub (GHCR).

Lost with its disk: its database, its OVAs, the other instances' SSH host keys, and its Terraform provider packages. Steps 6 and 7 and [After](#after-either-part) put the first three back. The worker fetches the packages again by itself.

## Names used here

Run everything in one window, from the repository's top folder, on an up-to-date `main`, with the VPN on.

```sh
setopt no_bang_hist interactive_comments
```

That line is for zsh, a Mac's shell. In bash, leave it out. Then:

```sh
ROOT=tenants/op-works                         # the console's Terraform root (console_vm in console/config/console.yml)
DIR=tf-config/tenants/op-works                # its folder
CONSOLE=console-vm.hostilecity.net            # its DNS name
ADDRESS=10.27.192.19                          # its reserved address, in op-works (10.27.192.16/28)
SAFE=~/console-recovery; mkdir -p "$SAFE"; chmod 700 "$SAFE"   # holds secrets: never in the repository
echo "$ROOT $DIR $CONSOLE $ADDRESS $SAFE"
```

**You see** `tenants/op-works tf-config/tenants/op-works console-vm.hostilecity.net 10.27.192.19`, then `console-recovery` in your home folder. **A new window needs both blocks again.**

**The two key files.** Copy each from your password manager, then run its line. `pbpaste` is what you copied.

```sh
(umask 077; { pbpaste; echo; } > "$SAFE/age.key")       # after copying the age identity
```

```sh
(umask 077; { pbpaste; echo; } > "$SAFE/deploy.key")    # after copying SSH_PRIVATE_KEY
```

```sh
age-keygen -y "$SAFE/age.key"
ssh-keygen -y -f "$SAFE/deploy.key"
ls -l "$SAFE"
```

**You see** a line that starts with `age1`, one that starts with `ssh-`, and `-rw-------` for both files. Part B needs only the first key. A dump you took by hand needs neither.

If `ssh engineer@$CONSOLE` times out, go through lb: put this in `~/.ssh/config`. Ansible uses it too.

```
Host console-vm.hostilecity.net
  ProxyJump engineer@lb.hostilecity.net
```

## A. The instance is lost

### 1. Make sure, and stop everything else

1. ESXi's host client: the instance is missing, or doesn't start. **If its disk is still there, keep it** until the end: turn the instance off, rename it to `console-old`, and take it out of autostart (**Actions**, **Autostart**, **Disable**), or a restart of the host brings a second console up.
2. GitHub, Actions: cancel any waiting **Deploy**. Until step 7, merge only step 4's pull request, and cancel the Deploy it may start.
3. Save the state:

   ```sh
   tf-config/bin/tf $ROOT init -input=false
   tf-config/bin/tf $ROOT state pull > "$SAFE/before.tfstate"
   grep -c '"module": "module.console"' "$SAFE/before.tfstate"
   ```

   **You see** 1 or more.
4. The tenant's network and rules are still there:

   ```sh
   tf-config/bin/tf network init -input=false
   tf-config/bin/tf network plan
   ```

   **You see** "No changes." Anything about `op-works`: the console won't work until it's put back. Read the plan, and apply it only if it does nothing else.

If a step says the state is locked, the worker held it when it died. Compare the lock's time with when the console went away, then `terraform -chdir=$DIR force-unlock LOCK_ID` (for the network, `-chdir=tf-config/projects/network`).

### 2. An image

Use your copy. **With none, your laptop builds one,** in about an hour: [images/README.md](../../images/README.md), Build. It needs Packer and Ansible, and two paths to **Protected Network** (`10.27.0.0/24`): your laptop signs in to the build VM there, and the build VM fetches its answers from your laptop. Allow Packer through your Mac's firewall. A build VM that sits at the installer's language or network question can't reach your laptop.

**You see** `ls -l /absolute/path/VERSION.ova`, and `shasum -a 256 -c VERSION.ova.sha256` says OK in its folder.

### 3. Make the instance again

1. **If ESXi still lists the old one** (as `console-old`), make Terraform forget it. This deletes nothing:

   ```sh
   terraform -chdir=$DIR state rm module.console.vsphere_virtual_machine.this
   ```

   **You see** "Successfully removed 1 resource instance(s)."
2. On a new branch, delete the move's leftovers if they're still there. The first would look for the old instance and stop the plan:

   ```sh
   git switch -c console-recovery
   git rm --ignore-unmatch tf-config/tenants/op-works/import_console.tf tf-config/projects/platform/removed_console.tf
   ```
3. Edit `$DIR/instance_console.tf`. Set `disk_label` to `"disk0"`, add `mac_address`, and for now add the lines marked `+`:

   ```hcl
   + module "console_cloud_init" {
   +   source     = "../../modules/cloud-init"
   +   hostname   = "console"
   +   domain     = "hostilecity.net"
   +   admin_user = var.admin_user
   +   ssh_keys   = var.admin_ssh_public_keys
   + }

     module "console" {
       ...
       disk_label  = "disk0"
       mac_address = "00:50:56:3f:00:01"
   +   ovf_path    = "/absolute/path/VERSION.ova"
   +   guestinfo   = module.console_cloud_init.guestinfo
     }
   ```

   The address is at the far end of the range the console gives out from, so it never gives this one to another instance.
4. **Reserve its IP address for the new card, before it starts.** OPNsense, **Services → Kea DHCP → Kea DHCPv4**, Reservations: change `10.27.192.19`'s MAC address to `00:50:56:3f:00:01`, or add it in `10.27.192.16/28`. **Apply**. Then nothing that uses the old address has to change.

   **You see** under **Leases DHCPv4** no live lease of `10.27.192.19`. If there's one, wait until it has run out.
5. **Keys.** The new instance trusts only those in `admin_ssh_public_keys` (`tf-config/generated/ssh_keys.tfvars`). On main that is yours and the console's worker's. Deploy's has to be there too, for this apply only. **Leave that file as it is:** `bin/tf` refuses to plan when it was edited. Put the whole list in your own `tf-config/terraform.tfvars` instead, which git ignores and which is read last. Copy the lines from `generated/ssh_keys.tfvars` and add Deploy's, which `ssh-keygen -y -f "$SAFE/deploy.key"` prints:

   ```hcl
   admin_ssh_public_keys = [
     "ssh-ed25519 AAAA... op-works-admin",
     "ssh-ed25519 AAAA... homelab-console-worker",
     "ssh-ed25519 AAAA... deploy",
   ]
   ```

   <a id="your-own-key-is-lost"></a>**Your own key is lost,** so another must stay in its place: change its line in that file on main, and its checksum: `sed 1,4d tf-config/generated/ssh_keys.tfvars | shasum -a 256` goes after `sha256:` on its line 3. Commit it with step 4's pull request, and use the new key in the list above. Once the console is back, **Settings, SSH keys** says that nobody added it there: press **Keep it**.
6. Plan it and read it:

   ```sh
   tf-config/bin/tf $ROOT init -input=false
   tf-config/bin/tf $ROOT plan -target=module.console -out="$SAFE/console.tfplan"
   ```

   **You see** it create `module.console.vsphere_virtual_machine.this` on `t_op_works`'s network, update or create its DNS record, and say **0 to destroy**. It may also create `terraform_data.rebuild`. **It must create the instance:** if it changes one, or does nothing, Terraform still holds the old one, and nothing new would be made. Do 3.1 again. Anything else: stop.
7. Apply it, and look:

   ```sh
   terraform -chdir=$DIR apply "$SAFE/console.tfplan"
   dig +short $CONSOLE
   ssh-keygen -R $CONSOLE
   ```

   **You see** `10.27.192.19`.
8. **Sign in, and check it is the new instance.** Its database password and your records go there next. Open its window in ESXi's host client first: its first start prints "SSH HOST KEY FINGERPRINTS" there. Then:

   ```sh
   ssh engineer@$CONSOLE 'hostname -f; ip -4 -br addr; sudo -n true && echo sudo works; df -h /'
   ```

   **ssh asks** whether you trust an ED25519 key. Say yes only if its `SHA256:...` is the one in ESXi's window. If the window no longer shows it, nobody can sign in there to look, since the image has no passwords. Then say yes only if OPNsense's **Leases DHCPv4** gives `10.27.192.19` to `00:50:56:3f:00:01`.

   **You see** the right name, `10.27.192.19`, "sudo works" and a disk of about 60 GB. **Another address** in 7 or 8: wait until the old lease has run out, restart the instance in ESXi, then plan and apply again so its DNS record follows.

**Now the tenant's rules,** on the new instance (`ssh engineer@$CONSOLE`). In the list, put OPNsense's `address:port` (`opnsense_url` in your `terraform.tfvars`) and the mail server's (`SMTP_ADDRESS` in GitHub's `console` environment):

```sh
targets='
storage.googleapis.com:443 oauth2.googleapis.com:443 www.googleapis.com:443
api.github.com:443 github.com:443 ghcr.io:443 pkg-containers.githubusercontent.com:443 raw.githubusercontent.com:443
registry.terraform.io:443 releases.hashicorp.com:443 release-assets.githubusercontent.com:443
api.cloudflare.com:443 deb.debian.org:80 security.debian.org:80 download.docker.com:443
registry-1.docker.io:443 auth.docker.io:443 production.cloudflare.docker.com:443 cdimage.debian.org:443
esxi.hostilecity.net:443 fleet-vm.hostilecity.net:443 lb.hostilecity.net:22 shadetree-vm.hostilecity.net:22
OPNSENSE:443 MAIL:587
'
for t in $targets; do timeout 5 bash -c "</dev/tcp/${t%:*}/${t##*:}" 2>/dev/null && echo "ok   $t" || echo "FAIL $t"; done
```

**You see** `ok` on every line. What each is for:

| Fails | The console can't | The rule |
|---|---|---|
| Google | Read Terraform's state, sign you in, back up | `Google_IPv4_Ranges` |
| GitHub, `ghcr.io` | Read main, open pull requests, be deployed | `GitHub_api`, `GitHub_git`, `GitHub_content`, `GHCR` |
| `registry.terraform.io`, `releases.hashicorp.com` | Plan anything: its provider packages went with its disk | `HashiCorp`, and GitHub's above |
| Cloudflare | Plan any instance's DNS record | `Cloudflare` |
| Debian, Docker | Install Docker and PostgreSQL (step 5) | `Debian` (80), `Docker_apt`, `Docker_Hub` |
| `cdimage.debian.org` | Build images | `Debian_ISO` |
| ESXi, OPNsense | Do anything to an instance or a rule | `homelab_mgmt` |
| Fleet Security | Use its fleet agents | In `access_tenant_fleet-security.tf`, from `op-works` |
| lb | Reach lb, and build images | `legacy_protected` (22) |
| shadetree | Reach instances in other tenants | `op-works` in `tenant_management`, `networks.auto.tfvars` |
| The mail server | Send alerts | `AWS_SES_SMTP_USE2` (587) |

The rules are in `tf-config/projects/network/access_tenant_op-works.tf` unless it says otherwise. One that fails though step 1.4 said "No changes.": its alias in OPNsense is empty or out of date (**Firewall → Diagnostics → Aliases**). Everything into the console, from lb's tunnel and runner, needs no rule while lb is on `10.27.0.0/24`.

### 4. Put its file right, on main

Take the lines marked `+` out again, and `admin_ssh_public_keys` out of your `terraform.tfvars`: left there, it would win over main's list in every plan from your laptop. Keep `disk_label = "disk0"` and `mac_address`. The image is on your laptop, so with `ovf_path` left in, every plan the console makes would fail. Then:

```sh
sed 1,4d $DIR/instance_console.tf | shasum -a 256     # put this after "sha256:" on line 3
tf-config/bin/tf $ROOT init -input=false
tf-config/bin/tf $ROOT plan -target=module.console
```

**You see** "No changes."

**If it changes or replaces anything, don't apply it.** Put the lines marked `+` back as they were, but with the path the console will have the image at: `ovf_path = "/rails/storage/images/VERSION/VERSION.ova"`. That is the form of every instance the console makes. Work out the checksum again. Your laptop can't plan it, so the console's first plan is the check ([After, 4 and 5](#after-either-part)).

Open a pull request and merge it. It must be on main before the console runs: main's old `disk_label` would plan the loss of the new disk. (The console refuses such a plan, but don't rely on that.)

### 5. Docker and PostgreSQL

Type or paste `DATABASE_PASSWORD`, as in GitHub, then Enter. Nothing shows:

```sh
read -rs CONSOLE_DB_PASSWORD; export CONSOLE_DB_PASSWORD
```

```sh
cd ansible
ansible-galaxy collection install -r requirements.yml
ansible-playbook playbook.yml --limit $CONSOLE --tags docker,postgres
cd ..
```

**You see** `failed=0` at the end, and `ssh engineer@$CONSOLE 'docker exec -u postgres postgres psql -Atc "select datname from pg_database"'` lists `console_production` and its `_cache`, `_queue` and `_cable`.

### 6. The database, before the console starts

The order matters. If Deploy runs first, it fills the database with empty tables and the worker starts.

1. On your laptop, get the newest dump and open it. With a dump you took by hand, copy it to `$SAFE/console.dump` instead.

   ```sh
   gcloud storage ls gs://BUCKET/pgdump/daily/console/console_production/ | tail -3
   gcloud storage cp gs://BUCKET/pgdump/daily/console/console_production/TIME.dump.age "$SAFE/"
   age -d -i "$SAFE/age.key" "$SAFE/TIME.dump.age" > "$SAFE/console.dump"
   ```

   **You see** `ls -lh "$SAFE/console.dump"` say a few MB, not 0.
2. Restore it:

   ```sh
   ssh engineer@$CONSOLE 'docker exec -i -u postgres postgres pg_restore --no-owner --exit-on-error --username=console --dbname=console_production' < "$SAFE/console.dump"
   ```

   **You see** nothing: it prints only errors.
3. **When was the backup?** This must print a date and time. Everything newer is unknown to the console:

   ```sh
   BACKUP=$(ssh engineer@$CONSOLE "docker exec -u postgres postgres psql -d console_production -Atc \"select to_char(max(occurred_at), 'YYYY-MM-DD HH24:MI:SS+00') from audit_events\""); echo "$BACKUP"
   ```
4. **Write down what it doesn't know:** every merge since that changed `tf-config`, with its files, by the console or by hand. You need the list in [After, 3](#after-either-part).

   ```sh
   git fetch origin
   git log origin/main --since="$BACKUP" --first-parent -m --no-renames --format='%n%s' --name-only -- tf-config | tee "$SAFE/lost-changes.txt"
   ```
5. **Settle the open pull requests** from `console/change-N` that were opened since: note what each asks for, and close it. Left open, the console closes them itself as soon as it makes its next change.
6. **One repair, before the console starts.** Move the change numbers past those GitHub has (91 on 2026-12-24), or a new change can't be pushed.

   ```sh
   LAST=$(git ls-remote origin 'refs/heads/console/change-*' | sed 's/.*change-//' | sort -n | tail -1); LAST=${LAST:-0}; echo "$LAST"
   echo "select setval('change_requests_id_seq', greatest($LAST, (select coalesce(max(id), 1) from change_requests)));" | ssh engineer@$CONSOLE 'docker exec -i -u postgres postgres psql -d console_production -v ON_ERROR_STOP=1'
   ```

**You see** a number that is `$LAST` or more.

### 7. Deploy

1. **The other instances' SSH keys.** The console kept them on its disk, so they're lost. It trusts whatever answers first, so give it the keys your laptop already trusts, before it starts. **You see** no `no key for` line:

   ```sh
   (cd ansible && ansible all --list-hosts) | tail -n +2 | tr -d ' ' | while read -r h; do
     ssh-keygen -F "$h" | grep -v '^#' || echo "no key for $h" >&2
   done > "$SAFE/known_hosts"
   ssh engineer@$CONSOLE 'docker volume create console_worker > /dev/null; D=$(docker volume inspect -f "{{.Mountpoint}}" console_worker)
     sudo install -d -o 1000 -g 1000 "$D" "$D/ssh" && sudo tee "$D/ssh/known_hosts" > /dev/null && sudo chown 1000:1000 "$D/ssh/known_hosts"' < "$SAFE/known_hosts"
   ```

   For each `no key for`, `ssh` to it once, and check the key it shows: on lb (`ssh-keygen -F NAME`), if lb knows it, or in the instance's window in ESXi, if you can sign in there. The image has no passwords, so instances made from it take no sign-in there. Then run this again.
2. In GitHub, the `console` environment's **variables**:
   - `DEPLOY_KNOWN_HOSTS`: the output of `ssh-keyscan -H $CONSOLE`. First compare the ED25519 line of `ssh-keyscan $CONSOLE 2>/dev/null | ssh-keygen -lf -` with `ssh-keygen -lF $CONSOLE`, the key you checked in 3.8. If `ssh-keyscan` prints nothing, run it on lb.
   - `IMAGE_BUILD_HTTP` starts with `10.27.192.19:`. Nothing else holds the address while it's the same. With another one, change `IMAGE_BUILD_HTTP`, and `DEPLOY_HOST`, `ORIGIN_HOST` and `DB_HOST` if they hold it.
3. Actions, **Deploy**, **Run workflow** on `main`, with **skip pause** ticked. It runs on lb's runner. Waiting for a runner for more than a minute: start the runner on lb.

**You see** Deploy go green, then the console opens at its own address and you can sign in. If the page doesn't load but Deploy is green, restart `cloudflared` on lb.

Go on to [After either part](#after-either-part).

## B. Only the database is lost

1. **Stop Deploys, then the console.** GitHub, Actions: cancel any waiting **Deploy**, and merge nothing until step 5 is done: a Deploy starts a new worker. Then stop web and worker, and note the two names:

   ```sh
   ssh engineer@$CONSOLE 'docker ps --filter label=service=console --format "{{.Names}}"'
   ssh engineer@$CONSOLE 'docker stop WORKER_NAME WEB_NAME'
   ```
2. **Set the damaged data aside.** Never delete it yet.
   - **PostgreSQL answers** (`docker exec -u postgres postgres psql -c '\l'`): on the instance,

     ```sh
     for db in console_production console_production_queue; do
       docker exec -u postgres postgres psql -c "ALTER DATABASE $db RENAME TO ${db}_broken"
       docker exec -u postgres postgres createdb --owner=console $db
     done
     ```

     The queue goes too: its jobs belong to the lost records. A database that's already gone only needs `createdb`.
   - **PostgreSQL doesn't start:** `docker stop postgres && sudo mv /opt/postgres/data /opt/postgres/data.broken` on the instance, then [step A5](#5-docker-and-postgresql). **If its data is on a volume** (`data_volume` in its services file), it's `sudo mv /srv/VOLUME/postgresql/17 /srv/VOLUME/postgres.broken` instead. Leave no copy inside `postgresql/`: step A5 would take it for a live database and stop.

   **You see** `docker exec -u postgres postgres psql -c '\l'` list an empty `console_production` and `console_production_queue`, owned by `console`.
3. **Restore:** [step A6](#6-the-database-before-the-console-starts), all of it.
4. **Start the web container first**, since it brings the tables up to date: `docker start WEB_NAME`.

   **You see** `docker logs --tail 50 WEB_NAME` show it listening and no migration error.
5. `docker start WORKER_NAME`.

Then [After either part](#after-either-part).

## After either part

1. **It works.** `https://APP_HOST/health` says `"status":"ok"` once the worker has run for a minute. A run the backup caught halfway shows as failed ("The worker stopped while it was running"). One that was still waiting fails too, and its change says "The console lost track of this change": check main before you try it again.
2. **It can open its credentials.** Settings, Integrations: **Test the saved settings** on each. If all fail to open, `CREDENTIALS_PRIVATE_KEY` isn't the key they were saved with.
   **Is the backup older than the last rotation of the console's SSH key?** Then the console has the key from before, and can't sign in anywhere. Settings, Integrations, Instance access shows its public key once it is tested. From your laptop, put it on each instance, and on main as in [Editing main's list of keys](console-setup.md#services-phase-4):

   ```sh
   ssh engineer@NAME 'cat >> ~/.ssh/authorized_keys' <<< 'ssh-ed25519 AAAA... homelab-console-worker'
   ```

   If main's `tf-config/generated/ssh_keys_removed.yml` has that key's fingerprint, take its entry out in the same pull request. Then rotate the key.
3. **Changes newer than the backup.** "No changes." in a plan doesn't mean the console's records are right. It writes some files from the last change it knows, so a new change there can **take out what was added since**. Go through `lost-changes.txt` before you change anything a file in it is about:

   | A file in the list | Until it's put right | How |
   |---|---|---|
   | `instance_NAME.tf`, `instance_NAME.services.yml` | Change nothing on that instance | Press **Refresh** on Instances (5, below): the plan reads both from main |
   | `instance_NAME.services.yml`, where `data_volume` changed: PostgreSQL's data was moved | **Don't rebuild or retire that instance, or detach or delete its volumes.** The console doesn't know of the move, so it wouldn't refuse, and the data may still be on the old disk | Below |
   | `access_tenant_NAME.tf` | Change no rule of that tenant | Add every missing rule again, all in **one** waiting change. Approve it only when its pull request takes out no rule you still want. Replacing one with the same rule is fine |
   | `generated/tenants.tfvars`, and a tenant's own `backend.tf` | Create and delete no tenant | No way yet. The console would write the file without that tenant, but the plan check refuses to remove its network, so the request fails and nothing changes. Ask for help on #174 |
   | Anything else (`*.tunnel.tf`, `access_control_*`, `volumes_*`) | Change nothing it's about | No way yet. The same |

   **A PostgreSQL move newer than the backup.** This lists the changes that moved one, or placed a new one:

   ```sh
   git log origin/main --since="$BACKUP" --first-parent -m -G'data_volume' --format='%n%h %s' --name-only -- 'tf-config/*.services.yml'
   ```

   For each instance it names, ask the instance where the data is, with its DNS name for `NAME`:

   ```sh
   ssh engineer@NAME 'systemctl is-active opw-postgres-move opw-postgres-move-recover; docker inspect postgres' | grep -E '^[a-z]+$|"Source": "(/srv|/opt/postgres/data)'
   ```

   - **You see** `active` or `activating` on either of the first two lines: a move still runs. Wait, and ask again.
   - **Neither, and `Source` fits main:** `/srv/VOLUME/postgresql/17` for `data_volume: VOLUME`, `/opt/postgres/data` for none. There's nothing to put right.
   - **Neither, and `Source` doesn't fit main:** the move stopped, and the data never left. On GitHub, **Revert** the move's pull request and merge that, then press **Refresh**. Until it's merged, change nothing on that instance.

   The console's list of static MAC addresses is as old as the backup too, but it skips any that an instance on main has.

   A change the console lists as waiting may have been merged or closed since: look at its pull request. If so, **don't approve it: reject it.**
4. **Part A only: the images.** Instances made from an image (`testbox` alone on 2026-12-24) name its file on the console's disk, and each plan of their tenant fails until a file is there. Terraform only checks that it exists, so put your image at each path:

   ```sh
   grep -hoE '/rails/storage/images/[^"]+\.ova' tf-config/projects/*/instance_*.tf tf-config/tenants/*/instance_*.tf | sort -u | while read -r p; do
     ssh engineer@$CONSOLE "docker exec -i \$(docker ps -qf label=role=worker | head -1) sh -c 'mkdir -p ${p%/*} && cat > $p'" < /absolute/path/VERSION.ova
   done
   ```

   Request and rebuild nothing yet: the image the console offers is one of these stand-ins.
5. **Nothing else moved.** Press **Refresh** on Instances. In part A the first plans say "This worker doesn't have … yet: fetching.", once for each provider. **You see** every tenant's plan end "No changes.", and the console's own instance with its address. Anything else: read it, approve nothing.

   Only then, in part A: **Images**, **Build now**, and promote the new build.
6. **Maintenance.** Look at each instance in maintenance before you apply services to a tunnel: a rename newer than the backup isn't known here, and applying can bring its app back.
7. **Turn the backup on again.** Part A: the services are in git, but the bucket's keys on the instance aren't. On its Services tab, **Check now**, then **Check and approve** what it finds. It leaves Docker and PostgreSQL alone there: the console runs on them. Then **Back up now** on the PostgreSQL tab. **You see** a new file in the bucket.
8. **The fleet agent.** The old one was enrolled by hand, so retire its host in Fleet Security yourself. Then install it from the console's Services tab.
9. **Autostart.** In part A, turn it on for the new instance in ESXi (**Actions**, **Autostart**, **Enable**), or the console stays off when the host restarts.
10. **An image on your laptop,** if you used the last one: [Before a disaster](#before-a-disaster).
11. After a normal day: delete `console-old`, the `_broken` databases, `data.broken` or `postgres.broken`, and `$SAFE`. Add how long this took, and what was wrong here, to #174.

## No backup

You can still have a working console: do part A or B without step A6, and allow yourself in with `bin/rails operators:allow EMAIL=you@example.com` in the web container. Then type every integration and secret again.

**But it won't know your new tenants.** Only legacy tenants are made in an empty database, and nothing reads the others back from git. Their instances keep running, and Terraform still manages them by hand from your laptop. Don't create a tenant with that console: it would write the tenants file without the ones it doesn't know, which the plan check refuses. Stop there and plan it.

So before that, look for any other copy:

- **The old disk,** if it still exists: attach it to another instance and look for `/opt/postgres/data`.
- **The dump from the move,** `~/console-move/console-db.sql.gz` on your laptop, if you kept it. It is from 2026-12-23, before the move: it has every server database in it, and the console still in `legacy/platform`. Step 6 can't restore it as it is. Ask for help on #174.

## What only a rehearsal can prove

A rehearsal is a second instance made by this runbook, never on the console's address, name or state (#174). Until then:

| Part | What is known | Still to prove |
|---|---|---|
| All of it | | That it works from start to end, and how long it takes |
| The backup | From reading the code: the one instance on main with a backup, shadetree, uses pgBackRest | The console backing up its own database by pg_dump, and your saved age identity opening it |
| Your saved keys | | That each is there, complete, and the one in use |
| An image from your laptop (A2) | The console builds with the same template | That a build VM on Protected Network reaches your laptop, on the VPN or your home network |
| Making it from your laptop (A3) | The console makes instances from an image the same way, with a static MAC address | From your laptop, in `op-works`, and that it takes its reserved address the first time |
| Checking the new SSH key (A3.8) | cloud-init prints its fingerprint at the first start, by default | That ESXi's window shows it long enough to read |
| Taking `ovf_path` out (A4) | A spike (#239) saw the plan run without the image | That it says "No changes." |
| Docker, PostgreSQL, Deploy (A5, A7) | Each works on its own | On a console made from today's hardened image: its firewall, the page through the tunnel, the preseed server |
| The restore (A6) | The console's own **Restore** runs the same command | Into `console_production`, and the web container starting on it |
| The change numbers (A6) | The command, on a scratch database | On a real one |
| SSH keys (A7), a new queue and a new PostgreSQL folder (B2) | From reading the code | All of it |
| Rules put back, and a PostgreSQL move the console doesn't know (After, 3), stand-in images (After, 4) | From reading the code, and the same spike | All of it |
| Provider packages fetched on an empty disk (After, 5) | The worker does it for one new version | For every provider at once, through `op-works`'s rules |
| No backup | | All of it |
