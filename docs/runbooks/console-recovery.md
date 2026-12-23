# Get the console back

For when the console's instance or its database is lost. You need your laptop, this repository and your password manager. You never need the console. **Your other instances keep running meanwhile:** take your time.

> **Nobody has tried this runbook**, on a real or a stand-in instance (#174). [What is known and what isn't](#what-has-been-tried) lists it part by part. Stop at any check that fails.

**Which part?**

- The instance is gone, or doesn't start: **[A](#a-the-instance-is-lost)**. About two hours, most of it building an image.
- The instance runs, but its database is damaged or gone: **[B](#b-only-the-database-is-lost)**. About half an hour.
- The page doesn't load, but both may be fine: on the instance, `docker ps` should list `postgres`, `kamal-proxy`, a web and a worker container. If one stopped, `docker start` it. Nothing here is needed yet.

## Before anything is lost

Check these today. Without the first two there is no way back to the console's records.

| What | Where it should be | Check |
|---|---|---|
| **A backup of `console_production`** | The Backup bucket, from the console's **PostgreSQL** tab, **Backups**, **Edit settings**: pg_dump, daily, database `console_production` | `gcloud storage ls gs://BUCKET/pgdump/daily/console/console_production/` lists one from last night |
| **The age identity** (`AGE-SECRET-KEY-1...`) | Your password manager, not only the console | It opens last night's dump (step 6) |
| **The credentials key pair** (`CREDENTIALS_PRIVATE_KEY`, `CREDENTIALS_PUBLIC_KEY`) | The `console` environment in GitHub, and your password manager: GitHub never shows a secret again | Both copies exist |
| `SECRET_KEY_BASE`, `SECOND_FACTOR_KEY`, `DATABASE_PASSWORD`, `TLS_CERT` and `TLS_KEY`, `SSH_PRIVATE_KEY`, and the other secrets in [console/README.md](../../console/README.md), Deploy | The same two places | The same |
| **The state bucket**, and a Google login that reads and writes it | Your laptop | `tf-config/bin/tf ROOT state list` lists `module.console` |
| ESXi's and Cloudflare's credentials | `tf-config/terraform.tfvars` on your laptop | The same root's `plan` runs |
| **An image** (an `.ova`) | A copy on your laptop. The console's own images are on its disk and are lost with it. | `shasum -a 256 -c VERSION.ova.sha256` |
| A runner for Deploy that isn't on the console's instance | GitHub, Settings, Actions, Runners | It shows Idle |

If the credentials key is lost, you type every integration's credential and service secret again. If `SECOND_FACTOR_KEY` is lost, reset each operator's authenticator. If the backup or the age identity is lost, [the records are gone](#no-backup).

## Names used here

Write yours down first. Run everything from the repository's top folder, on an up-to-date `main`.

```sh
ROOT=platform                         # the console's Terraform root today, legacy tenant platform (console_vm in console/config/console.yml)
DIR=tf-config/projects/platform       # its folder. Once the console has moved: ROOT=tenants/NAME and DIR=tf-config/tenants/NAME
HOST=console.example.net              # the console's DNS name
SAFE=~/console-recovery; mkdir -p "$SAFE"; chmod 700 "$SAFE"   # holds secrets: never in the repository
```

## A. The instance is lost

### 1. Make sure, and stop everything else

- ESXi's host client: the instance is missing, or doesn't start. **If its disk is still there, keep it** until the end: rename the instance to `console-old`, leave it off, and take it out of autostart (**Actions**, **Autostart**, **Disable**), or a restart of the host brings a second console up.
- GitHub, Actions: cancel any waiting **Deploy**. Until step 7, merge only step 4's pull request, and cancel the Deploy it may start.
- Save the state:

```sh
tf-config/bin/tf $ROOT init -input=false
tf-config/bin/tf $ROOT state pull > "$SAFE/before.tfstate"
```

**Check:** `grep -c '"module": "module.console"' "$SAFE/before.tfstate"` is 1 or more.

If a later step says the state is locked, the worker held it when it died. Compare the lock's time with when the console went away, then `terraform -chdir=$DIR force-unlock LOCK_ID`.

### 2. An image

Use your copy. With none, build one, about an hour: [images/README.md](../../images/README.md), Build.

**Check:** `ls -l /absolute/path/VERSION.ova`. Its folder has `VERSION.ova.sha256`, and `shasum -a 256 -c` on it says OK.

### 3. Make the instance again

1. If ESXi still lists the old one (as `console-old`), make Terraform forget it. This deletes nothing:

   ```sh
   terraform -chdir=$DIR state rm module.console.vsphere_virtual_machine.this
   ```
2. On a new branch, edit `$DIR/instance_console.tf`. Set `disk_label` to `"disk0"`, and for now add the lines marked `+`:

   ```hcl
   + module "console_cloud_init" {
   +   source     = "../../modules/cloud-init"
   +   hostname   = "console"
   +   dns_name   = "console"        # the part of HOST before the zone
   +   domain     = "example.net"    # as dns_zone below
   +   admin_user = var.admin_user
   +   ssh_keys   = var.admin_ssh_public_keys
   + }

     module "console" {
       ...
       disk_label = "disk0"
   +   ovf_path   = "/absolute/path/VERSION.ova"
   +   guestinfo  = module.console_cloud_init.guestinfo
     }
   ```
3. The new instance trusts only the keys in `admin_ssh_public_keys` (`tf-config/shared.tfvars`). Yours, Deploy's (`ssh-keygen -y -f DEPLOY_KEY_FILE` prints it) and the console's worker's must be there. The worker's is in `~/.ssh/authorized_keys` on every other instance. Add what's missing, for this apply only.
4. Plan it, read it, apply it:

   ```sh
   tf-config/bin/tf $ROOT init -input=false
   tf-config/bin/tf $ROOT plan -target=module.console -out="$SAFE/console.tfplan"
   terraform -chdir=$DIR apply "$SAFE/console.tfplan"
   ```

   **Apply only if** the plan creates `module.console.vsphere_virtual_machine.this`, updates or creates its DNS record, and says **0 to destroy**. It may also create `terraform_data.rebuild`. Anything about another instance: stop.

**Check:** `dig +short $HOST` gives the new address (flush your resolver if it gives the old one). Then:

```sh
ssh-keygen -R $HOST
ssh engineer@$HOST 'hostname -f; sudo -n true && echo sudo works; df -h /'
```

The name is right, sudo works and the disk has its full size.

### 4. Put its file right, on main

Take the lines marked `+` out again, and any key you added. Keep `disk_label = "disk0"`. The image is on your laptop, so with `ovf_path` left in, every plan the console makes would fail. Then:

```sh
sed 1,4d $DIR/instance_console.tf | shasum -a 256     # put this after "sha256:" on line 3
tf-config/bin/tf $ROOT init -input=false
tf-config/bin/tf $ROOT plan -target=module.console
```

**Check:** "No changes." Then go on below.

**If it changes or replaces anything, don't apply it.** Put the lines marked `+` back as they were, but with the path the console will have the image at: `ovf_path = "/rails/storage/images/VERSION/VERSION.ova"`. That is the form of every instance the console makes. Work out the checksum again. Your laptop can't plan it, so the console's first plan is the check ([After, 4 and 5](#after-either-part)).

Open a pull request and merge it. It must be on main before the console runs: main's old `disk_label` would plan the loss of the new disk. (The console refuses such a plan, but don't rely on that.)

### 5. Docker and PostgreSQL

```sh
cd ansible
ansible-galaxy collection install -r requirements.yml
read -rs CONSOLE_DB_PASSWORD; export CONSOLE_DB_PASSWORD       # DATABASE_PASSWORD, as in GitHub
ansible-playbook playbook.yml --limit $HOST --tags docker,postgres
cd ..
```

**Check:** it ends `failed=0`, and `ssh engineer@$HOST 'docker exec -u postgres postgres psql -Atc "select datname from pg_database"'` lists `console_production` and its `_cache`, `_queue` and `_cable`.

### 6. The database, before the console starts

The order matters. If Deploy runs first, it fills the database with empty tables and the worker starts.

1. On your laptop, get the newest dump and open it. `console` in the path is the folder the PostgreSQL tab shows.

   ```sh
   gcloud storage ls gs://BUCKET/pgdump/daily/console/console_production/ | tail -3
   gcloud storage cp gs://BUCKET/pgdump/daily/console/console_production/TIME.dump.age "$SAFE/"
   age -d -i AGE_IDENTITY_FILE "$SAFE/TIME.dump.age" > "$SAFE/console.dump"
   ```
2. Restore it:

   ```sh
   ssh engineer@$HOST 'docker exec -i -u postgres postgres pg_restore --no-owner --exit-on-error --role=console --dbname=console_production' < "$SAFE/console.dump"
   ```
3. **When was the backup?** This must print a date and time. Everything newer is unknown to the console:

   ```sh
   BACKUP=$(ssh engineer@$HOST "docker exec -u postgres postgres psql -d console_production -Atc \"select to_char(max(occurred_at), 'YYYY-MM-DD HH24:MI:SS+00') from audit_events\""); echo "$BACKUP"
   ```
4. **Write down what it doesn't know:** the changes merged since, with their files. You need the list in [After, 3](#after-either-part).

   ```sh
   git fetch origin
   git log origin/main --since="$BACKUP" --grep='(change #[0-9]*)$' --first-parent -m --format='%n%s' --name-only | tee "$SAFE/lost-changes.txt"
   ```
5. **Settle the open pull requests** from `console/change-N` that were opened since: note what each asks for, and close it. Left open, the console closes them itself as soon as it makes its next change.
6. **Two repairs, before the console starts.** End the runs that were waiting when the backup was taken: their jobs are gone, and each would block every later run like it. And move the change numbers past those GitHub has, or a new change can't be pushed.

   ```sh
   LAST=$(git ls-remote origin 'refs/heads/console/change-*' | sed 's/.*change-//' | sort -n | tail -1); LAST=${LAST:-0}; echo "$LAST"
   ssh engineer@$HOST "docker exec -i -u postgres postgres psql -d console_production -v ON_ERROR_STOP=1" <<SQL
   update runs set queued_job_id = null where state = 'queued';
   select setval('change_requests_id_seq', greatest($LAST, (select coalesce(max(id), 1) from change_requests)));
   SQL
   ```

**Check:** the restore printed no error, and the last command shows a number that is `$LAST` or more.

### 7. Deploy

1. **The other instances' SSH keys.** The console kept them on its disk, so they're lost. It trusts whatever answers first, so give it the keys your laptop already trusts, before it starts:

   ```sh
   (cd ansible && ansible all --list-hosts) | tail -n +2 | tr -d ' ' | while read -r h; do
     ssh-keygen -F "$h" | grep -v '^#' || echo "no key for $h" >&2
   done > "$SAFE/known_hosts"
   ssh engineer@$HOST 'docker volume create console_worker > /dev/null; D=$(docker volume inspect -f "{{.Mountpoint}}" console_worker)
     sudo install -d -o 1000 -g 1000 "$D" "$D/ssh" && sudo tee "$D/ssh/known_hosts" > /dev/null && sudo chown 1000:1000 "$D/ssh/known_hosts"' < "$SAFE/known_hosts"
   ```

   For each `no key for`, compare the key with the instance's window in ESXi, as below, and `ssh` to it once. Then run this again.
2. In GitHub, the `console` environment's **variables**:
   - `DEPLOY_KNOWN_HOSTS`: the output of `ssh-keyscan -H $HOST`. First compare `ssh-keyscan $HOST 2>/dev/null | ssh-keygen -lf -` with `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` in the instance's window in ESXi.
   - `IMAGE_BUILD_HTTP`: the new address, the same port. Give the instance a reservation in OPNsense (Kea DHCPv4), with its new MAC address, so it keeps it.
   - `DEPLOY_HOST`, `ORIGIN_HOST` and `DB_HOST`, only if they hold the old address.
3. Actions, **Deploy**, **Run workflow** on `main`, with **skip pause** ticked.

**Check:** Deploy is green, then the console opens at its own address and you can sign in. If the page doesn't load but Deploy is green, restart `cloudflared` on the tunnel's instance: it may hold the old address.

Go on to [After either part](#after-either-part).

## B. Only the database is lost

1. **Stop Deploys, then the console.** GitHub, Actions: cancel any waiting **Deploy**, and merge nothing until step 6 is done: a Deploy starts a new worker. Then stop web and worker, and note the two names:

   ```sh
   ssh engineer@$HOST 'docker ps --filter label=service=console --format "{{.Names}}"'
   ssh engineer@$HOST 'docker stop WORKER_NAME WEB_NAME'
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
   - **PostgreSQL doesn't start:** `docker stop postgres && sudo mv /opt/postgres/data /opt/postgres/data.broken` on the instance (its folder is on the PostgreSQL tab if you chose a volume), then [step A5](#5-docker-and-postgresql).

   **Check:** `docker exec -u postgres postgres psql -c '\l'` lists an empty `console_production` and `console_production_queue`, owned by `console`.
3. **Restore:** [step A6](#6-the-database-before-the-console-starts), all of it.
4. **Keep the images.** On the instance. A worker that starts deletes each image its records don't know: the newest ones after a restore, all of them without one.

   ```sh
   D=$(docker volume inspect -f "{{.Mountpoint}}" console_worker)      # step 6 uses it too: stay in this window
   sudo cp -al "$D/images" "$D/images-kept"        # links: no space needed
   ```

   **Check:** `sudo ls "$D/images-kept"` lists a folder for each image.
5. **Start the web container first**, since it brings the tables up to date: `docker start WEB_NAME`.

   **Check:** `docker logs --tail 50 WEB_NAME` shows it listening and no migration error.
6. `docker start WORKER_NAME`. After a minute, put back what it deleted, and compare: `sudo cp -al --update=none "$D/images-kept/." "$D/images/"; sudo ls "$D/images"`. **Do this again after every Deploy or restart** while `images-kept` is needed ([below](#until-the-worker-is-safe-to-start)).

Then [After either part](#after-either-part).

## After either part

1. **It works.** `https://APP_HOST/health` says `"status":"ok"` once the worker has run for a minute. A run the backup caught halfway shows as failed ("The worker stopped while it was running").
2. **It can open its credentials.** Settings, Integrations: **Test the saved settings** on each. If all fail to open, `CREDENTIALS_PRIVATE_KEY` isn't the key they were saved with.
3. **Changes newer than the backup.** "No changes." in a plan doesn't mean the console's records are right. It writes some files from the last change it knows, so a new change there can **take out what was added since**. Go through `lost-changes.txt` before you change anything a file in it is about:

   | A file in the list | Until it's put right | How |
   |---|---|---|
   | `instance_NAME.tf`, `instance_NAME.services.yml` | Change nothing on that instance | Press **Refresh** on Instances (5, below): the plan reads both from main |
   | `access_tenant_NAME.tf` | Change no rule of that tenant | Add every missing rule again, all in **one** waiting change. Approve it only when its pull request takes out no rule you still want. Replacing one with the same rule is fine |
   | `generated/tenants.tfvars`, and a tenant's own `backend.tf` | **Create, change and delete no tenant at all** | No way yet: the console would write the file without that tenant, and so remove its network. Ask for help on #174 |
   | Anything else (`*.tunnel.tf`, `access_control_*`, `volumes_*`) | Change nothing it's about | No way yet. The same |

   A change the console lists as waiting may have been merged or closed since: look at its pull request. If so, **don't approve it: reject it.**
4. **Part A only: the images.** Instances made from an image name its file on the console's disk, and each plan of their tenant fails until a file is there. Terraform only checks that it exists, so put your image at each path:

   ```sh
   grep -hoE '/rails/storage/images/[^"]+\.ova' tf-config/projects/*/instance_*.tf tf-config/tenants/*/instance_*.tf | sort -u | while read -r p; do
     ssh engineer@$HOST "docker exec -i \$(docker ps -qf label=role=worker | head -1) sh -c 'mkdir -p ${p%/*} && cat > $p'" < /absolute/path/VERSION.ova
   done
   ```

   Do this again after every Deploy or restart, for the reason [below](#until-the-worker-is-safe-to-start). Request and rebuild nothing yet: the image the console offers is one of these stand-ins.
5. **Nothing else moved.** Press **Refresh** on Instances. **Check:** every tenant's plan ends "No changes.", and the console's own instance shows its new address. Anything else: read it, approve nothing.

   Only then, in part A: **Images**, **Build now**, and promote the new build. A build also deletes old images it thinks nothing uses, so the console must have seen every instance first.
6. **Maintenance.** Look at each instance in maintenance before you apply services to a tunnel: a rename newer than the backup isn't known here, and applying can bring its app back.
7. **Turn the backup on again.** Part A: the services are in git, but the bucket's keys on the instance aren't. On its Services tab, **Check now**, then **Check and approve** what it finds. **Check:** **Back up now** on the PostgreSQL tab, and a new file in the bucket.
8. The fleet agent, if the console had one: retire the old host in fleet-cmdb, then install it from the Services tab.
9. After a normal day: delete `console-old`, the `_broken` databases or `data.broken`, `images-kept` ([when it can go](#until-the-worker-is-safe-to-start)), and `$SAFE`. Add how long this took, and what was wrong here, to #174.

## Until the worker is safe to start

Two steps are by hand only because of how the worker starts today: keeping the images (B4, B6 and After, 4's "again"), and ending the waiting runs (the first line of the SQL in A6). #474 makes both safe in code. Skip them once it is deployed, and take them out of this page.

Until then, `images-kept` can go once every image in it is listed as built on the console's Images page, or no instance's file on main names it.

## No backup

You can still have a working console: do part A or B without step A6 (in part B, **B4 still counts**: with no records, every image goes), and allow yourself in with `bin/rails operators:allow EMAIL=you@example.com` in the web container. Then type every integration and secret again.

**But it won't know your new tenants.** Only legacy tenants are made in an empty database, and nothing reads the others back from git. Their instances keep running, and Terraform still manages them by hand from your laptop. Don't create a tenant with that console: it would write the tenants file without the ones it doesn't know. Stop there and plan it.

If the old disk still exists, try it first: attach it to another instance and look for `/opt/postgres/data`.

## What has been tried

| Part | Tried? |
|---|---|
| This runbook from start to end, and how long it takes | **No** |
| A backup of the console's own database, and restoring one | **No.** On 2026-12-23 its services file on main has no backup: turn it on first |
| Making an instance from an image; Docker, PostgreSQL and Deploy | Yes, each on its own, many times. Not on a console made from today's hardened image |
| Making it from your laptop, then taking `ovf_path` out (A3, A4) | **Partly.** A spike (#239) saw the plan run without the image, but didn't record that it changed nothing |
| The restore command (A6) | The console's own **Restore** runs the same one. Not into `console_production` |
| The repairs in A6 | The commands, on a scratch database. Not on a real one |
| A new queue (B2), PostgreSQL on a new folder (B2), keeping the images (B4, B6), the SSH keys (A7) | **No.** From reading the code |
| Putting lost rules back (After, 3) | **No.** From reading the code |
| Stand-in image files (After, 4) | **No.** From the same spike: Terraform only looked for the file |
| No backup | **No** |
