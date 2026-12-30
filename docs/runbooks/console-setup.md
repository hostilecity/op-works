# Console setup: what the owner configures

The steps the console's features need from you, in the order they become useful. Each section says which feature needs it. Settings pages are under **Settings** in the console. Saving a credential needs your second factor.

## Start here: the order to do it in

Each step links to its section below or to its own runbook.

1. **Deploy settings.** In the `console` environment's variables (console/README.md), set `IMAGE_BUILD_HTTP` to the console VM's **private IP** and a port of 1024 or above, such as `192.168.1.10:8800`: Deploy refuses anything else, and starts the preseed accessory itself.
2. **Lock down Actions (#150).** Follow `docs/backlog/specs/ops-actions-lockdown.md` (summarised at the top of `docs/runbooks/runner-vms.md`): fork pull requests wait for approval, the runner group allows only `deploy.yml` on `main` (with "Allow public repositories" on), and a ruleset on `main`; a ruleset on `.github/workflows/**` too, if your plan offers it.
3. **Services (Phase 4).** [Services](#services-phase-4): the worker's SSH key, its public key on the VMs, and service secrets. Then press Check now on an instance.
3a. **Fleet agent (FLEET-AGENT-SERVICE).** [Fleet agent](#fleet-agent-fleet-agent-service): the Fleet Security integration, with its public dashboard address, and a rule for each tenant whose instances run the agent. The release is chosen when the agent is installed.
4. **Network access (ACCESS-POLICIES).** [Network access policies](#network-access-policies-access-policies): the OPNsense integration and `network_interfaces`.
5. **Database backups (Phase 5).** [Database backups](#database-backups-phase-5-p5-agent): the bucket, its accounts, lifecycle rules and the age identity kept offline; the Backup bucket integration; then a policy per instance with postgres, a check, a restore test, and a restore. **Include the console's own instance:** without a backup of it, [console-recovery.md](console-recovery.md) can't bring its records back.
6. **Acceptance evidence.** P4-ACCEPT (#41) and P5-ACCEPT (#45) list what to try and record on the real VMs; the console's run logs are the evidence.
7. **Move Deploy's runner off lb (#50), when you're ready.** `docs/runbooks/runner-vms.md` has the steps; it asks for the instance through the console, in a tenant. Until then lb keeps the `op-works-deploy` label.
8. **Tenants (ACCESS-SEGMENTS).** [Tenants](#tenants-access-segments): new instances go only into a tenant, so do this before you request the first one.

## Services (Phase 4)

The console checks and applies Ansible roles on VMs over SSH from its worker.

1. **Make the worker a key.** On any machine, run `ssh-keygen -t ed25519 -N '' -C homelab-console-worker -f console-worker`. Keep the private key only long enough to paste it in step 2, then delete both files.
2. **Settings → Integrations → Instance access (SSH).**
   - **User:** the admin user cloud-init creates (`admin_user` in `tf-config/shared.tfvars`, `engineer` today). Images are built with passwordless sudo for this name (`/etc/sudoers.d/90-op-works`). If it ever changes, build a new image, and on existing VMs correct or remove that file.
   - **Private key:** the contents of `console-worker`.

   Save, and the test shows the public key.
3. **Put the public key on the VMs that exist already.** The console puts it on each instance it makes or rebuilds by itself. `tf-config/generated/ssh_keys.tfvars` doesn't need it. Listed there, it isn't added twice. A VM you make yourself with `tf-config/bin/tf` gets only the keys listed there.
   - Append the key to `~engineer/.ssh/authorized_keys` on each one, for example with `ssh-copy-id -f -i console-worker.pub engineer@<vm>`.
   - **VMs not made by the console** (imported, such as `shadetree`): the user also needs passwordless sudo, or Ansible stops with "Missing sudo password". On the VM: `echo 'engineer ALL=(ALL) NOPASSWD:ALL' | sudo tee /etc/sudoers.d/90-op-works >/dev/null && sudo chmod 0440 /etc/sudoers.d/90-op-works && sudo visudo -cf /etc/sudoers.d/90-op-works`.
4. **Settings → Service secrets.** Set each name the page lists as "Not set", such as `SHADETREE_DB_PASSWORD`, to the value the service uses today. Values must be 8 characters or more, on one line. They're sealed to the worker and never shown again.
5. **Check.** On an instance with services, press **Check now**. The run should end "In sync" or "Drifted". "Drifted" means Ansible would change something, and nothing was changed.

**Replacing the key.** While the console can sign in, use **Rotate** on its key in Settings, SSH keys: it does all of this by itself. By hand, when the console has lost its key: add the new public key to each instance before you save the new private key, then remove the old one from them once Settings, Instance access lists none with an earlier key. The daily size check updates that list. New and rebuilt instances get the new key. A change waiting for approval is planned again with it, and asks for approval again.

If main lists the old key, Settings, SSH keys says "The console's earlier key. Take it off main". The console gives it to no instance meanwhile; `tf-config/bin/tf` still does. Delete its line in a pull request, as below.

**Editing main's list of keys.** It is in `tf-config/generated/ssh_keys.tfvars`. The console and `bin/tf` plan nothing while that isn't as the console wrote it. If a run says so:

1. Put its lines right: those who should be able to sign in, and nobody you don't know.
2. Put the output of `sed 1,4d tf-config/generated/ssh_keys.tfvars | shasum -a 256` after `sha256:` on that file's line 3.
3. Merge it by a pull request, then **Refresh** on Instances.

**Host keys.** The worker trusts each VM's SSH host key the first time it connects, and refuses a different key later. If a VM is created again under the same name, forget its old key in the worker container:

```
docker exec -it $(docker ps -qf label=role=worker | head -1) ssh-keygen -R <its DNS name> -f storage/ssh/known_hosts
```

The DNS name is on the instance's page: it isn't always made from the instance's name. A **Rebuild** or a **Rename** from the console needs none of this.

After a change of an instance's DNS name, the worker takes no new key: it moves the old one to the new name. If a run says that no key is pinned under the new name, pin it by hand:

1. On the instance, from ESXi's own console, read its key's fingerprint: `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`.
2. In the worker container, read the key that answers at its address, into a file of its own, and its fingerprint:

   ```
   docker exec -it $(docker ps -qf label=role=worker | head -1) sh -c 'ssh-keyscan -t ed25519 <address> 2>/dev/null | sed "s/^[^ ]*/<dns name>/" > /tmp/scanned && ssh-keygen -lf /tmp/scanned'
   ```

3. **Compare the two.** If they differ, stop: something else answers at that address. Add nothing, delete `/tmp/scanned`, and check the address, and what else has it, before you try again.
4. If they are the same, add it:

   ```
   docker exec -it $(docker ps -qf label=role=worker | head -1) sh -c 'cat /tmp/scanned >> storage/ssh/known_hosts && rm /tmp/scanned'
   ```

**A folder that refuses even root.** Before a volume is taken off an instance, its empty folder `/srv/<name>` is made unwritable, so nothing fills the system disk unseen. Attaching the volume again undoes that. If it never comes back and you want to use or remove the folder ("Operation not permitted"), check on the instance that nothing is mounted there, then open it:

```
findmnt /srv/<name> || sudo chattr -i /srv/<name>
```

## Fleet agent (FLEET-AGENT-SERVICE)

The fleet agent is a service like the others: Install on an instance's Services tab, or tick it in Request instance's Services step. The worker pre-registers the host in Fleet Security when it installs it (ADR 0015).

1. **Settings → Integrations → Fleet Security.**
   - **API address:** Fleet Security's private agent hostname, `https://`, such as `https://fleet-vm.hostilecity.net`.
   - **Public dashboard address:** Fleet Security's public dashboard name, `https://` with no path. "Open in Fleet Security" links go there, and saving refuses an API address with this name, so the credential never goes through the tunnel. (Owner, 2026-12-17: this was `fleet_cmdb_dashboard_url` in `config/console.yml`.)
   - **Certificate fingerprint:** for a Cloudflare Origin certificate, which the console doesn't trust: the test of an untrusted host shows it.
   - **Service credential:** from Fleet Security's Settings, Service credentials, with `hosts:read`, `hosts:preregister`, `hosts:retire` and `hosts:reenroll` only.

   Save, and the test should pass every line. An integration saved before the public dashboard address existed shows "Not set up" until you add it; the saved credential is kept, and saving the address alone doesn't ask for it again.
2. **Reaching Fleet Security.** Expose Fleet Security's HTTPS on its instance's Overview, under **Who can reach it**. An instance in another tenant needs a rule to it, and in a protected or private tenant one to an alias that holds `raw.githubusercontent.com`, 443. The install lists what is missing and adds it in the same change.
3. **Releases.** Nothing to set. The install dialog offers the releases Fleet Security serves (its `agent-v` tags on GitHub that it has imported), the latest chosen; pick another only to hold one back. Fleet Security's rollouts upgrade and roll back the agent after that. To offer a new release, import it on Fleet Security's Agents page.

## Network access policies (ACCESS-POLICIES)

The console writes OPNsense rules through Terraform's network project (ADR 0016). It owns only its own `opw_` aliases and `opw <name> ...` rules.

1. **Settings → Integrations → OPNsense:** the firewall's address, the certificate fingerprint if it's self-signed, and an API `key:secret`. The key's user should hold only the privileges the hint lists. The test reads filter, alias and NAT, and is refused the system and firmware APIs.
2. **Tell the console which interface each network is on.**
   - In OPNsense, **Interfaces → Assignments** shows each subnet's identifier (`lan`, `opt1`, ...).
   - Put them in `tf-config/projects/network/networks.auto.tfvars` through a pull request:
     ```
     network_interfaces = {
       public    = "opt1"
       protected = "lan"
       private   = "opt2"
     }
     wan_interface = "wan"
     ```
   - Until a network is listed here, any plan that uses it fails with a message saying so.
3. **Rule order.** The console's rules live in OPNsense's automation filter (Firewall → Automation → Filter), with sequence 5000. OPNsense evaluates automation rules before the rules on each interface's tab, so a console grant applies even where a hand-made interface rule would block. Within the automation filter, rules run in sequence order, so add any automation rules of your own with a lower sequence to run first. Confirm this on your OPNsense version after the first grant: the rule shows in Firewall → Diagnostics, and the traffic passes. Port forwards (internet grants) need OPNsense 26.1 or later.
4. **Use it** (ACCESS-PORTS). An instance's **Network** card has **Expose port**, which saves at once and opens nothing by itself. Its tenant's **Network** tab has the rules: **Add inbound rule** lets a tenant, a legacy network, an instance on one, your VPN (7), or the internet (a port forward on a WAN port, public tenants only) reach exposed ports you tick. Each opens a change of the network project, which you approve on its page. An instance still on a legacy /24 is read-only here. Retiring an instance opens a change that takes it out of its tenant's rules.
5. **Check.** After the first applied rule, OPNsense lists aliases named `opw_<instance>_<hash>` and rules described `opw <tenant> rule ...` under **Firewall → Automation → Filter**. A hand-made rule is unchanged after any number of applies (AC-6.2).
6. **Outbound to your own aliases (ACCESS-EGRESS).** Make the alias in OPNsense (Firewall → Aliases), for example a URL table in JSON of `https://api.fastly.com/public-ip-list` with the path `.addresses`. Then press **Sync now** on the tenant's **Network** tab, or wait for the daily read, and choose it under **Add outbound rule**, **OPNsense alias**. The rule is for every instance of the tenant. The console never creates, edits or deletes your aliases. If you delete one that a rule uses, the rule is flagged, and the network project's plan fails until you restore the alias or remove the rule.
7. **Your VPN as a source (optional).** With this, **Add inbound rule** also offers **VPN**: every device on it. Not for a private tenant (ADR 0024).
   - **Give it an interface of its own.** In OPNsense, **Interfaces → Assignments**: assign the VPN's device (`wg0`, `ovpns1`), enable it, and give it no address. Restart WireGuard after that. Do this from your home LAN, since the VPN drops.
   - **Check its addresses.** A WireGuard instance's tunnel address has its network's mask, such as `10.10.10.1/24`, never `/32`. An OpenVPN server's topology is **subnet**. Otherwise a rule from the VPN lets no client in.
   - **Tell the console.** Add `vpn = "optN"` to `network_interfaces` above, through a pull request, with the identifier that Assignments shows for the VPN in place of `optN`. It is never one in `tf-config/generated/tenants.tfvars`: those are tenants', and the plan refuses them. VPN is offered once main's network project is planned again.
   - **It only allows.** If a rule that you made on the VPN's interface, on its group (**WireGuard (Group)**, **OpenVPN (Group)**) or under **Floating**, which comes first, lets it reach everything, a rule from the console changes nothing. The console never changes or removes yours.
   - **To tighten it without locking yourself out,** work from your home LAN with OPNsense's page open over WAN, not over the VPN:
     1. On the VPN's interface, add rules for what you need it for: OPNsense's page and DNS, ESXi (443), SSH (22) to your instances, and anything else you open over it.
     2. Turn the wide rule off, on the interface, the group and under Floating, and apply. Don't delete it yet.
     3. Connect the VPN anew and try each of them. If one fails, turn the wide rule on again.
     4. Once all work for a few days, delete it.

## Tenants (ACCESS-SEGMENTS)

Each new tenant has its own VLAN and /28 (ADR 0021, ADR 0023). Before the first one, after the move to Kea (`docs/runbooks/dhcp-kea.md`):

1. **Settings → Integrations → ESXi host networking:** the same host as the ESXi host integration, the user `op-works-net`, and its password. The test passes only if that account holds **Host.Config.Network** and nothing that manages VMs, other host configuration or permissions. The console uses it for the host root (`tf-config/projects/host`, tenants' port groups) and nowhere else.
2. **The OPNsense key's user also needs Interfaces: Assignments,** for the worker to assign each tenant's interface (the spike showed that privilege alone is enough). **Diagnostics: Show States** is optional: with it, taking a rule away also ends the connections it let in. It also lets the key end any other.
3. **`tenant_management`** in `tf-config/projects/network/networks.auto.tfvars` lists where SSH into tenants comes from: the worker's and runner's network and its OPNsense interface, seeded as `legacy_protected = { interface = "lan", net = "10.27.0.0/24" }`. A tenant's plan refuses to run with it empty. When the console and runner move into tenants, add theirs, then drop the legacy one.
4. **`tenant_baseline`** in the same file lists what every tenant may reach besides DNS and time, whatever its posture, such as the fleet agent's API. Only a public tenant has HTTP and HTTPS out built in; a protected or private one reaches the internet by egress grants to your aliases only (ADR 0024).
5. **The state bucket account reaches `tenants/` as well as `projects/`** (TENANT-CREATE; owner, 2026-12-13). Each new tenant's state is `tenants/<name>`, and Create tenant is refused until the state bucket integration lists both prefixes. Widen the account's IAM condition on the bucket to both, for object access and for listing:

   Look at the bucket's bindings first, and note the old one's role and condition:

   ```
   gcloud storage buckets get-iam-policy gs://STATE_BUCKET --format=yaml
   ```

   Write the condition to a file. Don't pass it inline with `--condition='title=...,expression=...'`: gcloud splits that flag on commas, and the expression has commas in it, so the command fails.

   ```
   cat > op-works-state.yaml <<'YAML'
   title: op-works-state
   description: op-works console state, projects/ and tenants/
   expression: >-
     resource.name.startsWith("projects/_/buckets/STATE_BUCKET/objects/projects/") ||
     resource.name.startsWith("projects/_/buckets/STATE_BUCKET/objects/tenants/") ||
     api.getAttribute("storage.googleapis.com/objectListPrefix", "").startsWith("projects/") ||
     api.getAttribute("storage.googleapis.com/objectListPrefix", "").startsWith("tenants/")
   YAML
   gcloud storage buckets add-iam-policy-binding gs://STATE_BUCKET --member="serviceAccount:STATE_ACCOUNT" --role=roles/storage.objectUser \
     --condition-from-file=op-works-state.yaml
   ```

   `roles/storage.objectUser` is enough: it reads, writes, lists and deletes objects, and the console never changes object ACLs, which is all `roles/storage.objectAdmin` adds.

   Then remove the old binding with the `projects/`-only condition. When its role differs from the new one, as when it was `roles/storage.objectAdmin`, remove every binding of that role for the account:

   ```
   gcloud storage buckets remove-iam-policy-binding gs://STATE_BUCKET --member="serviceAccount:STATE_ACCOUNT" --role=roles/storage.objectAdmin --all
   ```

   When it has the same role as the new one, `--all` would remove the new binding too: write the old condition to its own file, as above, and pass it with `--condition-from-file` instead. Run `get-iam-policy` again: the account must hold one binding, `roles/storage.objectUser` with the `op-works-state` condition. Then in **Settings → Integrations → State bucket**, set the prefixes to `projects/, tenants/` and test it: it must list under each and be refused a listing of the whole bucket.
6. **The switch** must carry each posture's VLAN range on the ports between ESXi and OPNsense: protected's 2701–2799 is done. Public and private are direct cables and need nothing.
7. **The VM account's role also needs VirtualMachine.Interact.Reset** (owner, 2026-12-12): after moving a VM into its tenant, the worker restarts its guest so it asks the tenant's DHCP for an address. In ESXi's host client, go to **Host → Manage → Security & users → Roles**, edit the VM account's role, and tick **Virtual machine → Interaction → Reset**. The ESXi host integration's test lists it among what the account needs. Without it, a move asks you to restart the VM by hand and waits. **Reboot** on an instance's page uses it too (INSTANCE-REBOOT).
   **To detach a volume** it needs one more, **VirtualMachine.Config.RemoveDisk** (owner, 2026-12-23), which covers every VM on the host: tick **Virtual machine → Change Configuration → Remove disk** in the same role. The same test says whether the account has it. Without it only Detach is refused.
8. **Convert the hand-written instance files** before moving their VMs: the conversion pull request rewrites them in the generated form, and each plans no change. A hand-written file's move is refused until then.
9. **The console's own VM** moves last, by hand: `docs/runbooks/move-console-to-tenant.md`.

## Database backups (Phase 5, P5-AGENT)

The `backup_agent` service backs up an instance's databases to a Cloud Storage bucket you own (ADR 0018): by `pg_dump` on a schedule, or by pgBackRest with WAL archived continuously. The console never holds a key that can change the bucket's settings, so you make the bucket, its folders, accounts and lifecycle rules once, by hand. Replace `BUCKET` and `PROJECT` below.

1. **Make the age identity, and keep it offline.** On a trusted machine, run `age-keygen -o op-works-backups.age`. Put the `AGE-SECRET-KEY-1...` line in your password manager. Without it no backup can be read, and every pgBackRest passphrase is derived from it.
2. **Make the bucket**, Standard class, soft delete for 30 days, and no public access:
   ```
   gcloud storage buckets create gs://BUCKET --project=PROJECT --location=us-central1 --default-storage-class=STANDARD \
     --uniform-bucket-level-access --public-access-prevention --soft-delete-duration=30d
   gcloud storage managed-folders create gs://BUCKET/pgdump/
   gcloud storage managed-folders create gs://BUCKET/pgbackrest/
   ```
3. **Make three service accounts**, each with one grant:
   ```
   for a in writer pgbackrest reader; do gcloud iam service-accounts create opw-backup-$a --project=PROJECT; done
   sa() { echo "serviceAccount:opw-backup-$1@PROJECT.iam.gserviceaccount.com"; }
   gcloud storage managed-folders add-iam-policy-binding gs://BUCKET/pgdump/ --member="$(sa writer)" --role=roles/storage.objectCreator
   gcloud storage managed-folders add-iam-policy-binding gs://BUCKET/pgbackrest/ --member="$(sa pgbackrest)" --role=roles/storage.objectUser
   gcloud storage buckets add-iam-policy-binding gs://BUCKET --member="$(sa reader)" --role=roles/storage.objectViewer
   ```
   The writer can only add objects under `pgdump/`, so a VM can't read, replace or delete a dump. pgBackRest's account reads, writes and deletes under `pgbackrest/`, which its expiry needs; soft delete covers a misuse.
4. **Set the lifecycle rules** for pg_dump's folders (pgBackRest expires its own). Save as `lifecycle.json`, adjusting the ages to the retention you want:
   ```
   {"rule": [
     {"action": {"type": "Delete"}, "condition": {"age": 14, "matchesPrefix": ["pgdump/daily/"]}},
     {"action": {"type": "Delete"}, "condition": {"age": 90, "matchesPrefix": ["pgdump/weekly/"]}},
     {"action": {"type": "Delete"}, "condition": {"age": 400, "matchesPrefix": ["pgdump/monthly/"]}}
   ]}
   ```
   Then `gcloud storage buckets update gs://BUCKET --lifecycle-file=lifecycle.json`. The connection test leaves a small file under `pgdump/daily/_check/` each time, which the daily rule removes.
5. **Make the keys and the bundle.** If your organization blocks key creation (`iam.disableServiceAccountKeyCreation`), allow it for this project first.
   ```
   for a in writer pgbackrest reader; do gcloud iam service-accounts keys create $a.json --iam-account=opw-backup-$a@PROJECT.iam.gserviceaccount.com; done
   jq -n --slurpfile w writer.json --slurpfile p pgbackrest.json --slurpfile r reader.json --arg a "$(grep AGE-SECRET-KEY op-works-backups.age)" \
     '{writer: $w[0], pgbackrest: $p[0], reader: $r[0], age_identity: $a}' > bundle.json
   ```
6. **Settings → Integrations → Backup bucket.** Bucket: `BUCKET`. Keys and age identity: the contents of `bundle.json`. Save, then **Test**. Every line should pass: the writer uploads and is refused reading and deleting, the reader reads and is refused deleting, pgBackRest's key lists `pgbackrest/` and is refused `pgdump/`. The test also shows the age recipient. Then delete `bundle.json` and the three key files.
7. **Turn backups on for an instance.** They're part of PostgreSQL: choose them when you install it, or on its **PostgreSQL** tab, **Backups**, **Edit settings**:
   - **Method:** `pg_dump` for small databases; `pgbackrest` for large ones or point-in-time restores. pgBackRest restarts postgres once, on a postgres image with pgBackRest in it.
   - **Databases:** the app's own, not `*_queue`, `*_cache` or `*_cable`.
   - **How often** (pg_dump only) and **At**, in your own time zone all year; one set before schedules had a zone stays in UTC until you choose yours beside it. pgBackRest runs a full backup on Sundays and a differential on other days, at that time.
   - **Full backups kept** (pgBackRest only, 4 if blank).

   Approve the pull request as usual. Check the VM with `systemctl list-timers 'op-works-backup*'`; after the first run, `/var/lib/op-works-backup/succeeded` has a line per backup, and objects appear in the bucket.

8. **Check it.** On the instance's PostgreSQL tab, in Backups, **Check backups now** reads the timers, the newest backups and WAL archiving; a check at 06:10 UTC each day, and one about two hours after each run, do the same and email an alert when a timer stopped, a backup is overdue or failed, or WAL archiving is off or failing. **Test restore** restores the newest backup into a scratch server on the VM and counts rows (the weekly test runs Mondays at 06:40 UTC); its result is under the Restore test row. For pg_dump the worker downloads the dump, so the VM needs free disk for one restored copy; for pgBackRest, room for the restored cluster. A test refused for room says how much is free and needed. **Back up now** starts one backup outside the schedule (`op-works-backup.service` for pg_dump, `op-works-backup-diff.service` for pgBackRest), refused while a backup runs; its size and duration show after the backup check its run starts when the unit ends.

9. **Restore.** In Backups, **Restore…** restores into a new database beside the original (`<database>_restored` by default), from the newest backup, or for pgBackRest from a moment you give in your own time zone, or in UTC with `UTC` after it (`YYYY-MM-DD HH:MM:SS`, no later than the newest archived WAL the last check saw). Nothing that exists is changed; the copy does add to the next pgBackRest backup's size until you drop it. Extensions the source has are made by the superuser first. The run checks free disk on both the backup folder's and postgres's filesystems. If a run is stopped part-way (the worker restarted), its message says so: drop the half-made database with `docker exec -u postgres postgres dropdb <name>`, and the next restore or restore test removes the scratch server and folder.

   **Replace** (the second choice under Into) does the swap for you, in two steps: the database's name typed and a new authenticator code. It is refused while a backup runs, or when the restore took so long that the full backup wouldn't fit before the run's deadline (the copy is then kept). The copy is made as `<database>_restoring` while the app runs, keeping its objects' grants, and given the original's owner, connection limit, database grants and settings (every object belongs to the app's user, as in any console restore; comments on the database aren't copied); then the original's connection limit goes to 0, refusing every role but superusers, and its sessions are ended (the app is down from here; its grants are left as they are; the app's role owns the database and could lift the limit with `ALTER DATABASE ... CONNECTION LIMIT -1`, which the app itself never runs), a full backup of the method in use is taken, and the original is renamed `<database>_before_<YYYYMMDDHHMM>`, refusing connections, as the copy takes its name. Check the app, then drop the old one: `docker exec -u postgres postgres dropdb <database>_before_<time>`. A failure before the swap sets the original's connection limit back and keeps the copy as `<database>_restoring` (drop it before trying again). If a replace stops part-way after the original refused connections (the worker restarted), finish or undo it by hand:
   ```
   # on the VM: see which names exist
   docker exec -u postgres postgres psql -c '\l shadetree_production*'
   # undo: set the original's connection limit back (the run's log has it, after OP_WORKS_RESTORE_CONNLIMIT; -1 is none), and drop the copy
   docker exec -u postgres postgres psql -c 'ALTER DATABASE shadetree_production CONNECTION LIMIT -1'
   docker exec -u postgres postgres dropdb shadetree_production_restoring
   # or finish, once the full backup has run: swap the names
   docker exec -u postgres postgres psql -c 'ALTER DATABASE shadetree_production RENAME TO shadetree_production_old'
   docker exec -u postgres postgres psql -c 'ALTER DATABASE shadetree_production_restoring RENAME TO shadetree_production'
   ```

   Object grants are restored by the app's user, signed in as itself. Extensions that PostgreSQL lets a database's owner make, such as `pg_trgm`, `pgcrypto` and `citext`, are the app's user's after a restore, whoever made them before. A grant the app's user couldn't make itself fails the restore, and nothing is replaced: one made by another role (a non-owner grantor), or on an extension's member objects (`GRANT ... ON FUNCTION pg_stat_statements(...)`, say). Then either restore into a new database and replace by hand, as above, with the grants made by their own roles afterwards; or move those grants into the app's own migrations, so the app's user grants them, and replace again.

10. **Maintenance and the minor upgrade.** The PostgreSQL tab is read hourly (Refresh reads it now). Its Hygiene items offer VACUUM ANALYZE, Reindex concurrently and End session, each a confirmed run in Activity that names only what the last read listed, from a read under two hours old (End session names the session by pid, database and start, so a reused pid is never ended). When the registry's `postgres:17` is a newer minor version than the server, the Version tile offers **Upgrade**: with a second factor (FR-S.2), Ansible applies the postgres and backup_agent roles with `postgres_pull` and `backup_agent_rebuild`, pulling the image again (and rebuilding pgBackRest's on it) and recreating the container, about 30 seconds without the database. It runs only while the last Ansible check of the VM is in step, under a day old and newer than the apply of the last services change to it, and no services change is open. Its read uses `docker buildx imagetools inspect postgres:17`, which needs the Docker buildx plugin (Docker's apt packages install it) and the registry reachable from the VM; without them the tile says it couldn't ask.

**Restoring by hand, without the console.** `<instance>` below is the folder the PostgreSQL tab shows: a renamed instance's is its first name. A pg_dump: `gcloud storage cp gs://BUCKET/pgdump/<period>/<instance>/<db>/<time>.dump.age .`, then `age -d -i op-works-backups.age <time>.dump.age > db.dump` and `pg_restore --dbname=<new database> db.dump`. A pgBackRest repository's passphrase is `printf 'pgbackrest:%s' <instance> | openssl dgst -sha256 -hmac "$(grep AGE-SECRET-KEY op-works-backups.age)" | awk '{print $NF}'`; put it in `repo1-cipher-pass` with the repository settings from `/etc/op-works-backup/pgbackrest/pgbackrest.conf`, and run `pgbackrest --stanza=main restore` into an empty data folder.

**The console's own database,** or its whole instance: follow [console-recovery.md](console-recovery.md). After restoring it, check what each instance in maintenance shows before you apply services to a tunnel. If an instance was renamed after that backup, the console no longer knows, and applying the tunnel's services can bring its app back.
