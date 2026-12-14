# Move the console's VM into a tenant (CONSOLE-MOVE-RUNBOOK)

The console moves every other VM into a tenant from the VM's Settings tab (TENANT-MOVE, [ADR 0023](../decisions/0023-tenants-own-roots-cross-state-moves.md) point 5). Its own VM is different: the worker that would run the move runs on it. Step 1 of a move switches the VM's network card, which cuts the worker off from ESXi, OPNsense, GitHub and the state bucket in the middle of its own run, and the restart ends it. So the owner decided (2026-12-12, ADR 0021 section 4; again 2026-12-13, ADR 0023 point 5) that it moves **by hand, last, with this runbook**. The console's Settings tab refuses the move and links here.

It's the move the console runs for any other VM, across Terraform states, done from your laptop with `tf-config/bin/tf`:

- `console` leaves legacy tenant `legacy/platform` (root `tf-config/projects/platform`, state `projects/platform`) for a new tenant. This runbook calls it `platform` (root `tf-config/tenants/platform`, state `tenants/platform`). If yours has another name, use it wherever this says `platform` without `projects/`.
- **The same files,** written by the console's own generator (`bin/rails tenants:move_files`), so nothing is typed by hand:
  - `tf-config/tenants/platform/instance_console.tf`: the VM in the one VM shape (VM-ONE-SHAPE), on the tenant's port group, with `disk_label = "Hard disk 1"` and its `dns_zone`;
  - `tf-config/tenants/platform/import_console.tf`: the import of the VM and of its DNS record;
  - `tf-config/tenants/platform/instance_console.services.yml`, moved unchanged;
  - `tf-config/projects/platform/removed_console.tf`: forget `module.console`, destroying nothing;
  - `tf-config/projects/network/access_console.tf`, rewritten as the tenant's, if the console has one.
- **The same applies, in the same order,** each from a saved plan you read first: the target (the import and the card), the source (the forget), the network project (the console's egress), then the restart, the address and the DNS record.
- **The same records.** `bin/rails tenants:move_records` moves the console's instance row, services, backup policy and history to the tenant, as a move's step 5 does, records its access file as the move wrote it, and proposes the tidy change.
- **A tenant of its own.** `platform` holds the console alone. lb, which faces the internet, sits in a tenant of its own with a grant to the console's HTTPS (step 2), so it doesn't share the worker's reach.

The VM keeps its disk, its image and its CIS-aligned settings: only its network card, its address and the roots that hold it change.

**Timing:** about two hours, most of it preparation. The console is down for 10–15 minutes, from the target's apply to the DNS check.

## The stopping points

Each step ends at a point you can roll back from. [Rollback](#rollback) has the way back from each.

| After | Where the console is | The way back |
|---|---|---|
| **A.** The pull request is open (step 5) | Unchanged, runs paused | Close it |
| **B.** The pull request is merged (step 7) | Unchanged, in `legacy/platform`'s state alone | Revert it |
| **C.** The target's apply failed part way (step 8.1) | Its card still on Protected Network; part or all of it imported into `platform`'s state too | `state rm` of the import addresses, then revert |
| **D.** The target's apply finished (step 8.1) | In both states, its card on `t_platform`, cut off | Card back, `state rm` of the import addresses, then revert. Or go on |
| **E.** The source's apply finished (step 8.2) | In `platform`'s state alone | Go on. Or reverse it with a second pull request |

## Before you start

### What must be true

- **The console is last out of `legacy/platform`.** Every other VM has left it, lb included, into a tenant of its own (for example `edge`), not `platform`. VMs of other legacy tenants (fleet, sandbox, security, shadetree, stg-shadetree on the legacy public /24) may still be there: step 1 gives the worker SSH to them.
- **The target tenant holds the console alone (recommended).** Make it from **Tenants → Create tenant** (protected), and **Write its root** if its page offers it. Its page must show it ready, with its VLAN, its /28 and its interface (`optN`), no VMs, and `tf-config/tenants/platform/` must be on main with its four files.

  Why alone: a tenant's egress and its `tenant_management` entry are one rule per tenant, since OPNsense can't tell one VM of a VLAN from another. Every VM in `platform` gets 443 to ESXi's management address and OPNsense's API, SMTP, fleet-cmdb, and SSH into every tenant and the legacy /24s. The owner keeps ESXi's management behind the VPN; lb runs the internet-facing tunnel connector.

  **The alternative, not recommended:** lb in `platform` with the console. Then lb and the console share a VLAN and need no grant between them, but lb gets all of the worker's reach above. A compromise of lb would then reach ESXi's management, OPNsense's API and SSH into every tenant. Take it only if you accept that, and say so on the move's pull request.
- **The console's instance file is in the generated form and the one VM shape:** `tf-config/projects/platform/instance_console.tf` has the generated header, `source = "../../modules/vm"`, `disk_label = "Hard disk 1"` and `dns_zone = "hostilecity.net"`. `legacy/platform`'s state holds the VM at `module.console.vsphere_virtual_machine.this` and its record at `module.console.cloudflare_record.this[0]` (step 5.1 checks).
- **The console's guest takes its address from DHCP.** On the console VM, `ip -4 addr show` lists its address as `dynamic`, and its network configuration (`/etc/network/interfaces`, netplan or systemd-networkd) says `dhcp`. If it's static, switch it to DHCP and reboot before the window, while it's still on the protected /24. A Kea reservation for it on the protected /24 (from the DHCP move) keeps its address there. It doesn't follow it into the tenant, and it's what a rollback comes back to: note it in OPNsense, **Services → Kea DHCPv4 → Reservations**.
- **Nothing else is in flight.** On the console:
  - **Changes** lists no open change on `legacy/platform`, `platform` or the network project, and no move holds any of them. Step 5 refuses otherwise.
  - **Runs** shows nothing queued or running.
  - No console change is merged and not deployed: the last **Deploy** on main succeeded at main's head. A Deploy in the window would start the worker you stopped, and deploy to the old address.
- **A maintenance window** of two hours, with no other work on the console. Merge nothing else to main from step 5 to step 10.
- **Your laptop** has:
  - a checkout of op-works, Terraform 1.17.3, `jq` and `dig`;
  - the credentials `tf-config/bin/tf` uses: `tf-config/terraform.tfvars` (vSphere, Cloudflare, OPNsense) and the state bucket's;
  - the VPN to ESXi, OPNsense and the console, and SSH to the console VM.

  Don't use the console VM, or a shell in its containers, for any Terraform step.
- **ESXi's host client,** for the restart and the VM's console window. The console's own pages are gone for part of the move.

Set these in the shell you'll use throughout, from the checkout's top. Keep the laptop on power, with sleep turned off, from step 7 to step 9: a laptop that sleeps mid-apply leaves the state locked and the apply's result in a local file (step 8, "If an apply is cut off").

```sh
M=~/console-move; mkdir -p "$M"; chmod 700 "$M"   # saved plans, state backups and the patch: never in the checkout, they hold credentials
C=console-vm.hostilecity.net                      # how you SSH to the console VM now
WEB='$(docker ps -qf label=role=web | head -1)'   # the console's web container, worked out on the VM
```

### 1. Let the worker reach what it needs from the tenant

From a tenant, OPNsense blocks every private range except what grants and egress allow, and passes only HTTP and HTTPS to the internet (ADR 0021 section 5). The tenant's baseline covers DNS to OPNsense on the tenant's gateway, and time. Everything else the worker reaches on a private address needs egress. A tenant's egress is one rule for the whole tenant: with the console alone in `platform`, only the console gets it.

| What the worker (or the VM) reaches | Where | Port | Needs |
|---|---|---|---|
| ESXi's API: Terraform, guest restarts, image builds | ESXi's management address | 443/TCP | egress |
| OPNsense's API: the network project, aliases, assignments | the address the OPNsense integration uses | 443/TCP | egress |
| fleet-cmdb's operator API, by its private name: pre-registering and retiring hosts, the integration's Test | fleet-cmdb's address | 443/TCP | egress |
| fleet-cmdb's agent API, for the console VM's own fleet agent | the same, unless `tenant_baseline` has `fleet_agent` | 443/TCP | egress (often the same rule) |
| Alert mail | `SMTP_ADDRESS` | its port, often 587/TCP | egress |
| Image builds: Packer's SSH into each build VM (`images/*.pkr.hcl`, `communicator = "ssh"`) | the protected /24, where build VMs boot | 22/TCP | egress, or an `images` tenant |
| Services, service checks and backups on VMs still on the legacy public /24 (fleet, sandbox, security, shadetree, stg-shadetree today) | `10.28.0.0/24` | 22/TCP | egress |
| The same on the legacy private /24, if it still holds a VM | `10.29.0.0/24` | 22/TCP | egress |
| SSH into VMs in tenants | every tenant's /28 | 22/TCP | `tenant_management` (step 3) |
| GitHub, the state bucket, the backup bucket, Cloudflare's API, ghcr.io, Debian's mirrors | the internet | 443/TCP | nothing |
| DNS and time | OPNsense on the tenant's gateway | 53, 123 | nothing: the baseline |

Image builds: either make an `images` tenant first and point builds at it (ADR 0021 section 4, proposed), or give `platform` egress to the protected /24 on 22, as above, and the build VMs a grant to the preseed port (step 2).

Legacy /24s: one egress per legacy /24 that still holds a VM, rather than moving every legacy VM first. The app VMs can move into their tenants at their own pace; until they do, the worker still runs their services, checks and backups over SSH. Drop each once its /24 is empty.

1. In OPNsense (**Firewall → Aliases**), make aliases for these, for example `homelab_mgmt` (ESXi and OPNsense), `fleet_cmdb_api`, `smtp_relay`, `legacy_public` (`10.28.0.0/24`), `legacy_private` (`10.29.0.0/24`, if needed) and, for builds, `legacy_protected` (`10.27.0.0/24`). Don't start their names with `opw_`. Check that OPNsense's GUI listens on the address in `homelab_mgmt` (**System → Settings → Administration → Listen interfaces**: "All", or one that includes that address's interface), since it's now reached across interfaces.
2. In the console, press **Sync now** on any instance's Access card.
3. Open **the console's Access tab**. Under **Allow egress to**, add each alias with its port and TCP, with a reason such as "the console's worker, from tenant platform". Approve and apply each.

   They go in the console's own access file. While it's on the protected /24 they change nothing it can reach. The move rewrites the file as `platform`'s, and the network project's apply (step 8.3) makes them `platform`'s rules before the console has an address there. If another VM of `platform` already holds one, the move leaves it out of the console's file: the tenant has it already.

   With the alternative (lb in `platform`), don't add them on lb's Access tab: keep them in the console's file, so they leave `platform` with the console if it ever moves on.

### 2. Let the right things reach the console in the tenant

On the console's Access tab, while it still answers:

- **lb's tunnel:** expose the console's HTTPS (kamal-proxy, 443) and grant it from lb's tenant (`edge` in the example). With the alternative, lb in `platform`, nothing.
- **Image builds' preseed fetch,** unless an `images` tenant exists: expose the preseed port (`IMAGE_BUILD_HTTP`'s) and grant it from network `protected`.
- **The deploy runner's SSH** needs nothing: `tenant_management`'s `legacy_protected` already lets the protected /24 SSH into every tenant.

A protected tenant takes grants from tenants, legacy networks and VMs, not from the internet. Step 5 refuses a grant `platform`'s posture doesn't take.

### 3. Let the worker SSH into tenants from its new place

`tenant_management` in `tf-config/projects/network/networks.auto.tfvars` lists where SSH into every tenant comes from. Add `platform` beside `legacy_protected`, with its interface and /28 from its tenant page:

```
tenant_management = {
  legacy_protected = { interface = "lan", net = "10.27.0.0/24" }
  platform         = { interface = "optN", net = "10.27.192.X/28" }
}
```

Open a pull request and merge it once Infra CI passes. Then, from your laptop on main, with the `touched` and `changed` helpers from step 7.3 defined in your shell:

```sh
tf-config/bin/tf network init -input=false
tf-config/bin/tf network plan -out="$M/mgmt.tfplan"
touched tf-config/projects/network "$M/mgmt.tfplan"; changed tf-config/projects/network "$M/mgmt.tfplan"
terraform -chdir=tf-config/projects/network apply "$M/mgmt.tfplan"
```

The plan must only add the SSH rules of the new entry: on its own interface (`platform`'s `optN`), one rule per tenant it may reach, nothing else, and `changed` prints nothing. Keep `legacy_protected`: the deploy runner, and you through it, reach tenants from there. Drop it once the runner has moved too.

### 4. Back up

- **The database:** dump it with `pg_dump` in the console's PostgreSQL container, and copy the file off the VM. If `console` has a backup policy, **Check backups now** on its Backups tab should also show a recent backup.
- **The VM:** take a snapshot of `console` in the host client (**Actions → Snapshots → Take snapshot**). Leave "Snapshot the virtual machine's memory" off.
- **The three states,** from your laptop on main:
  ```sh
  tf-config/bin/tf platform init -input=false
  tf-config/bin/tf platform state pull > "$M/projects-platform.tfstate"
  tf-config/bin/tf tenants/platform init -input=false
  tf-config/bin/tf tenants/platform state pull > "$M/tenants-platform.tfstate"
  tf-config/bin/tf network init -input=false
  tf-config/bin/tf network state pull > "$M/projects-network.tfstate"
  ```
  The second is the empty state `platform`'s creation wrote.

## Write the files (the console still up)

### 5. Write them with the console's generator, and open the pull request

The window starts here. Pause runs first, as a deploy does, so no run changes these roots while the files are written and reviewed. It refuses while an apply, an image build or anything else that changes infrastructure is running: wait, and run it again.

```sh
ssh "$C" "docker exec $WEB bin/rails runner 'r = DeployPause.pause!(revision: %q(console-move)); puts r.paused ? %q(Paused.) : %q(Busy: runs ) + r.busy.map(&:id).join(%q(, ))'"
```

Queued runs wait while it holds. It lifts itself after the worker's stop timeout plus 30 minutes (3 hours 30 by default), so if the review takes longer, run it again.

1. **The DNS record's import ID,** from `legacy/platform`'s state:
   ```sh
   RECORD_ID=$(tf-config/bin/tf platform state pull | jq -r '.resources[] | select(.module == "module.console" and .type == "cloudflare_record" and .name == "this") | .instances[] | select(.index_key == 0) | "\(.attributes.zone_id)/\(.attributes.id)"')
   echo "$RECORD_ID"
   ```
   It must print one `<32 hex digits>/<32 hex digits>`. Nothing means the state still has the record at `cloudflare_record.this`, without `[0]`: apply `legacy/platform` once from the console (VM-ONE-SHAPE's `moved` block) and try again.
2. **Main's `tf-config`, into the console's web container,** as a scratch repository:
   ```sh
   git fetch origin
   git archive origin/main tf-config | ssh "$C" "docker exec -i $WEB sh -c 'rm -rf /tmp/move && mkdir /tmp/move && tar -C /tmp/move -xf - && cd /tmp/move && git init -q && git add -A && git -c user.name=move -c user.email=move@localhost commit -qm main'"
   ```
3. **The files.** The task checks everything a move from the Settings tab checks, but the console's own refusal: `platform` ready with room, nothing open or held on the three roots, the instance file in the one shape, one disk, its services file as the console wrote it, grants the tenant's posture takes, no tidy change open for `console`. Then it writes the files with the generator a move's propose run uses, into `/tmp/move`:
   ```sh
   ssh "$C" "docker exec -e ROOT=/tmp/move -e RECORD_ID=$RECORD_ID $WEB bin/rails 'tenants:move_files[console,platform]'"
   ```
   It prints each file it wrote or deleted:
   ```
   Created tf-config/tenants/platform/instance_console.tf
   Created tf-config/tenants/platform/import_console.tf
   Created tf-config/tenants/platform/instance_console.services.yml
   Deleted tf-config/projects/platform/instance_console.tf
   Deleted tf-config/projects/platform/instance_console.services.yml
   Created tf-config/projects/platform/removed_console.tf
   Updated tf-config/projects/network/access_console.tf
   ```
   The last line only if the console has an access file (steps 1 and 2). `Refused: ...` means the task stopped before writing, or partway on a file it won't overwrite: fix what it says, then run 2 and 3 again. Step 2 starts `/tmp/move` afresh from main, so nothing from the refused run is kept.
4. **Bring them back** as a patch, and apply it on a new branch:
   ```sh
   ssh "$C" "docker exec $WEB sh -c 'cd /tmp/move && git add -A && git diff --cached --binary'" > "$M/files.patch"
   git switch -c console-move origin/main
   git apply --index "$M/files.patch"
   git status --short
   ```
5. **Read the diff.** `git diff --cached -M` must show:
   - `instance_console.tf` renamed into `tf-config/tenants/platform/`, its module changing in one line only: `network_id` from `module.placement.network_ids.protected` to `module.placement.tenant_network_id`. `disk_label = "Hard disk 1"` and `dns_zone = "hostilecity.net"` are as they were. Its checksum line changes too.
   - `instance_console.services.yml` renamed, unchanged.
   - `import_console.tf`, new: `module.console.vsphere_virtual_machine.this` from `"/ha-datacenter/vm/console"`, and `module.console.cloudflare_record.this[0]` from `$RECORD_ID`.
   - `removed_console.tf`, new: `from = module.console`, with `destroy = false`.
   - `access_console.tf`, if there: `network = "tenant"`, `tenant = "platform"`, and its egress on `platform`'s side. Its exposures and grants as they were.
6. **Save the reverse move's files** for stopping point E, while the console is easy to reach. They're the same two files the other way round, from the same generator:
   ```sh
   mkdir -p "$M/reverse"
   ssh "$C" "docker exec -e RECORD_ID=$RECORD_ID $WEB bin/rails runner 'print Generated::MoveFiles::ImportFile.new(tenant: %q(legacy/platform), name: %q(console), record_id: ENV.fetch(%q(RECORD_ID))).content'" > "$M/reverse/import_console.tf"
   ssh "$C" "docker exec $WEB bin/rails runner 'print Generated::MoveFiles::RemovedFile.new(tenant: %q(platform), name: %q(console)).content'" > "$M/reverse/removed_console.tf"
   ```
7. **Commit, push and open a pull request,** for example "Move console into tenant platform, by hand (CONSOLE-MOVE-RUNBOOK)", and wait for Infra CI. It's reviewed and merged by hand, not through the console's approval, since the console can't apply it. **Don't merge it yet.**

Stopping point **A**.

## Move (the console down)

### 6. Stop the worker

Runs are paused since step 5. Check the console's **Runs** page shows nothing running: a run that started before the pause must finish first, since stopping the worker would cut it off. Then, on the console VM (`ssh "$C"`), note the worker container's name for step 10, and stop it:

```sh
docker ps --filter label=role=worker --format '{{.Names}}'
docker stop $(docker ps -qf label=role=worker)
```

Make no change from the console's pages from here to step 13, an agent-version change included: they would queue behind the pause and run against roots the console's records don't match yet.

The web role keeps answering until the target's apply.

### 7. Merge, then save and read the three plans

1. Merge the pull request from step 5.
2. Save each root's plan from main, before applying any:
   ```sh
   git switch main && git pull --ff-only
   for r in tenants/platform platform network; do tf-config/bin/tf "$r" init -input=false; done   # the merge added module.console to tenants/platform
   tf-config/bin/tf tenants/platform plan -out="$M/target.tfplan"
   tf-config/bin/tf platform plan -out="$M/source.tfplan"
   tf-config/bin/tf network plan -out="$M/network.tfplan"
   ```

   Stopping point **B**.
3. **Read each plan.** `terraform -chdir=<root> show <plan>` gives it in words. These helpers list every resource it touches (`touched`), the top-level attributes each in-place update changes, leaving out what's only known after the apply (`changed`, as the console's move check reads them: `MoveCheck#beyond_network` and `record_beyond`), and count the VMs whose `disk` changes (`disks`):
   ```sh
   touched() { terraform -chdir="$1" show -json "$2" | jq -r '.resource_changes[] | select(.change.actions != ["no-op"] or .change.importing) | "\(.change.actions | join("+"))\(if .change.importing then " (import \(.change.importing.id))" else "" end) \(.address)"'; }
   changed() { terraform -chdir="$1" show -json "$2" | jq -c '.resource_changes[] | select(.change.actions == ["update"]) | .change as $c | {a: .address, k: [([$c.before, $c.after] | map(keys) | add | unique[]) as $k | select($c.before[$k] != $c.after[$k] and ($c.after_unknown[$k] // false) != true) | $k]}'; }
   disks() { terraform -chdir="$1" show -json "$2" | jq '[.resource_changes[] | select(.type == "vsphere_virtual_machine" and .change.before != null and .change.before.disk != .change.after.disk)] | length'; }
   touched tf-config/tenants/platform "$M/target.tfplan";  changed tf-config/tenants/platform "$M/target.tfplan";  disks tf-config/tenants/platform "$M/target.tfplan"
   touched tf-config/projects/platform "$M/source.tfplan"; disks tf-config/projects/platform "$M/source.tfplan"
   touched tf-config/projects/network "$M/network.tfplan"; changed tf-config/projects/network "$M/network.tfplan"
   ```
   Never post `show -json`'s output or a saved plan anywhere: they hold the credentials.

   | Root | Must show, and nothing else | Its summary |
   |---|---|---|
   | Target, `tenants/platform` | `update (import /ha-datacenter/vm/console) module.console.vsphere_virtual_machine.this`, whose `changed` line has `k` `["network_interface"]`: in words, only `network_interface[0].network_id`, from Protected Network's to `t_platform`'s. `update (import <RECORD_ID>) module.console.cloudflare_record.this[0]`, whose `k` is `["allow_overwrite","content"]`: `content` the same address, and `allow_overwrite`, which the import doesn't read back (VM-ONE-SHAPE's spike step 7, #239). Under "Changes to Outputs", `console-ipv4` is added: expected. | 2 to import, 0 to add, 2 to change, 0 to destroy |
   | Source, `platform` | `forget module.console.vsphere_virtual_machine.this` and `forget module.console.cloudflare_record.this[0]`. Nothing of lb or the spike. Under "Changes to Outputs", `console-ipv4` is removed: expected. | 0 to add, 0 to change, 0 to destroy, 2 to forget |
   | Network | Only the console's egress rules, `module.access_console.opnsense_firewall_filter.egress["<id>"]`: each moving onto `platform`'s interface (`optN`), from `platform`'s alias in place of the console's host alias, as an update or a replacement; deleted for one the tenant already held. With no egress of its own, "No changes." | Only those |

   **Any other change means stop:** a create, a destroy or a replace of the VM or its record, another address, an interface, an alias, Kea, or another VM's rules. Don't apply; roll back from stopping point **B**. **Any `disk` change means stop,** whatever else the plan shows: both `disks` lines must print `0`. `disks` is stricter than the console's own disk check (`disk_refusals`): it counts any difference in `disk` at all, so a `0` here passes that check too.

### 8. Apply, in order

Apply each saved plan as it was read. `tf-config/bin/tf` adds variable files, which an apply of a saved plan doesn't take, so apply with `terraform` itself, as the worker does.

**If an apply is cut off** (the laptop slept, the VPN or the terminal dropped), before anything else:

1. Look for `errored.tfstate` in the directory you ran `terraform` from. Terraform writes it when it can't save state to the bucket. If it's there, push it, then move it out of the way:
   ```sh
   terraform -chdir=<root> state push "$PWD/errored.tfstate" && mv errored.tfstate "$M/"
   ```
2. If a later command says the state is locked, check the lock is stale: no `terraform` of yours still running (`pgrep -fl terraform`), and the lock's "Created" time is the cut-off apply's. Only then:
   ```sh
   terraform -chdir=<root> force-unlock <lock ID from the message>
   ```
3. `terraform -chdir=<root> state list | grep '^module.console\.'` and the host client's Network adapter 1 tell you where you are: for the target, C (card on Protected Network) or D (card on `t_platform`); for the source, D (it still lists `module.console`) or E (it doesn't).

1. **The target.** It imports the VM and its record, and moves its card to `t_platform` in place:
   ```sh
   terraform -chdir=tf-config/tenants/platform apply -lock-timeout=5m "$M/target.tfplan"
   ```
   **Check:** `terraform -chdir=tf-config/tenants/platform state list` lists `module.console.vsphere_virtual_machine.this` and `module.console.cloudflare_record.this[0]`, and the host client shows `console`'s Network adapter 1 on `t_platform`. The console is now cut off: its guest still holds its old address, on the new VLAN.

   **If it fails:** stopping point **C** if the host client still shows the card on Protected Network, else **D**. Fix the cause and plan and apply the target again (it plans what's left of the import, plus the card), or roll back.

   Stopping point **D**.
2. **The source.** It only forgets `module.console`; nothing is destroyed:
   ```sh
   terraform -chdir=tf-config/projects/platform apply -lock-timeout=5m "$M/source.tfplan"
   ```
   **Check:** `terraform -chdir=tf-config/projects/platform state list | grep '^module.console\.'` prints nothing, and the host client still lists `console`, powered on. **If it fails:** the VM is in both states, its card on `t_platform`. Plan the source again, read it as in step 7 (forget only), and apply it.

   Stopping point **E**.
3. **The network project.** The console's egress rules become `platform`'s, before it has an address there:
   ```sh
   terraform -chdir=tf-config/projects/network apply -lock-timeout=5m "$M/network.tfplan"
   ```
   **Check:** OPNsense's **Firewall → Rules → `t_platform`** lists the console's egress rules. **If it fails:** plan the network project again, read it as in step 7, and apply it.

### 9. Restart, its address, its DNS record

1. **Restart.** In the host client, open `console` and choose **Actions → Guest OS → Restart**. Use **Power → Reset** only if guest tools don't answer.
2. **Its address.** Wait for the summary to show an IP address in `platform`'s DHCP range: the block's address plus 2 to plus 14 (for `10.27.192.0/28`, `10.27.192.2` to `10.27.192.14`). OPNsense's **Services → Kea DHCPv4 → Leases** lists it too. No address after a few minutes means one of these:
   - the guest has a static address: fix it in the VM's console window;
   - the uplink doesn't carry `platform`'s VLAN: switch2's trunk to the ESXi host;
   - Kea doesn't serve `t_platform`.
3. **Its record,** with a plan targeted at it:
   ```sh
   tf-config/bin/tf tenants/platform plan -target=module.console.cloudflare_record.this -out="$M/dns.tfplan"
   touched tf-config/tenants/platform "$M/dns.tfplan"; changed tf-config/tenants/platform "$M/dns.tfplan"
   terraform -chdir=tf-config/tenants/platform apply -lock-timeout=5m "$M/dns.tfplan"
   ```
   The plan must change only `module.console.cloudflare_record.this[0]`, `k` `["content"]`, from the old address to the new one. Anything else means stop: don't apply it.
4. **Flush the old answer** from OPNsense's resolver, which lb and the tenants use. On OPNsense's shell:
   ```sh
   unbound-control -c /var/unbound/unbound.conf flush console-vm.hostilecity.net
   ```
   or restart Unbound in **Services → Unbound DNS → General**. Then refresh the aliases, so the console's host alias, which the grants on it use, follows now rather than within the hour:
   ```sh
   configctl filter refresh_aliases
   ```
5. **Check the name,** from OPNsense's resolver and from lb (reached through a host on the protected /24). Both must give the new address:
   ```sh
   dig +short console-vm.hostilecity.net @<OPNsense's address>
   ssh -J <the deploy runner> lb 'dig +short console-vm.hostilecity.net'
   ```
6. **The tunnel.** Open the console's URL. If the tunnel can't reach it, restart cloudflared on lb (`sudo systemctl restart cloudflared`, or its container), since it may still hold the old address.

Don't wait out the record's hour (owner, 2026-12-12): the flush and the alias refresh above bring OPNsense up to date.

### 10. Tell the console's database, then start the worker

The worker is still stopped, so no plan has seen the move. Move the records first, so the next plans find the console where it is.

From here on, reach the console VM at its new address through a host on the protected /24, since `tenant_management` lets only that /24 and `platform` SSH into a tenant (for example `ssh -J <the deploy runner> <new address>`), or use its console window in the host client.

1. Move its records, naming yourself for the audit log and the move's merge commit (from step 7):
   ```sh
   docker exec -e ACTOR=<your operator email> -e MERGE_SHA=<the merge commit> $(docker ps -qf label=role=web | head -1) bin/rails 'tenants:move_records[console,platform]'
   ```
   It refuses unless runs are paused. In one transaction, as a move's step 5 does, it moves the console's instance row (its protection with it), its services and backup policy, and its backup, service and size history to `platform`. If the move rewrote the console's access file, it records that file as main has it now, as an applied change, so the Access tab and the egress the console holds read what's on main. It records "Move by hand recorded" in the audit log, and proposes the tidy change. Until `console_vm` names `platform` (step 12), that audit entry is what makes the console still refuse a move of its own VM. Runs and changes keep the tenant they ran in, and backups in the bucket are keyed by the VM's name, so nothing moves there. It prints:
   ```
   console's instance, services, backup policy and history, service checks and sizes are tenant platform's.
   Change #N deletes import_console.tf and removed_console.tf: its plans run once the worker is back.
   ```
2. Start the worker, then lift the pause. The second prints `true`:
   ```sh
   docker start <the container from step 6>
   docker exec $(docker ps -qf label=role=web | head -1) bin/rails runner 'p DeployPause.resume!'
   ```

## Check (the console back)

### 11. The worker's reach, and the integrations

1. In **Settings → Integrations**, press **Test** on each. Each must pass from the new address:
   - **ESXi host** and **ESXi host networking**
   - **OPNsense**
   - **GitHub**
   - **State bucket**
   - **Backup bucket**, if set up
   - **Cloudflare**
   - **fleet-cmdb**: its operator API, by its private name
   - **VM access (SSH)**
2. Press **Refresh** on Instances. `platform`'s plan and `legacy/platform`'s must both end "No changes." That shows the worker cloned from GitHub, read both states from the bucket, and refreshed ESXi and Cloudflare. `console` is listed in `platform` with its new address.
3. Press **Check now** on an instance with services in another tenant, and on one still on the legacy public /24 (shadetree, for example): the worker reaches both over SSH.
4. **Alert mail.** The worker alone holds the SMTP password. Check `ALERT_EMAIL` is set on the worker (`docker exec $(docker ps -qf label=role=worker | head -1) printenv ALERT_EMAIL` prints your address), then send a test, and check it arrives:
   ```sh
   docker exec $(docker ps -qf label=role=worker | head -1) bin/rails runner 'p Alerts.deliver(subject: "Test after the console moved", body: "SMTP works from tenant platform.")'
   ```
   It prints `true` once the mail is sent.
5. **The tidy change** (step 13) has its two plans and its pull request: a push to GitHub from the new address.

**If any check fails** and adding the egress it lacks (step 1) doesn't fix it within the window, roll back from stopping point **E**.

### 12. Update what still holds the old address

The console can't change these (`MoveRequest::HOLDERS`):

- The GitHub `console` environment's variables:
  - `DEPLOY_HOST` and `DEPLOY_KNOWN_HOSTS`, if they name the address rather than `console-vm.hostilecity.net`;
  - `IMAGE_BUILD_HTTP`: the new address, the same port. It must be an IP address, so give the console a Kea reservation in `platform`'s /28 (**Services → Kea DHCPv4 → Reservations**, its MAC from the host client) to keep it. The preseed accessory stays down until the Deploy below starts it on the new address;
  - `DB_HOST`, if it names the address;
  - `TRUSTED_PROXIES` needs nothing: it names lb, not the console.
- The tunnel's origin (`ORIGIN_HOST`), if it names the address rather than a name.
- `known_hosts` on any machine that reaches the console by address.
- **`console_vm` in `console/config/console.yml`:** `{ tenant: platform, name: console }`. Until this is deployed, the console knows its own VM only by the "Move by hand recorded" audit entry (`MoveRequest.console_vm?`), and new VMs get its protection only by name in `legacy/platform`. Open a pull request with this line and merge it once Console CI passes, **before you approve the tidy change**. Its Deploy goes to the new `DEPLOY_HOST`, and starts the preseed accessory on the new `IMAGE_BUILD_HTTP`.

Once that Deploy has finished:

- **An image build.** Press **Build now** on **Images**. Its run must reach the build VM over SSH and serve the preseed, and its test boot must pass.
- **fleet-cmdb:** **Test** on its integration again, and the console's host there shows the new address after the agent's next report.

Delete the step 4 snapshot once everything has run normally for a day.

### 13. The tidy change

`tenants:move_records` proposed it, as the console does after a move: it deletes `tf-config/tenants/platform/import_console.tf` and `tf-config/projects/platform/removed_console.tf`. Until it's applied, no VM named `console` is requested or moved into either root, and `console` isn't resized.

Approve it on its page once step 12's Deploy has finished and both plans show "No changes." It needs no second factor (owner, 2026-12-13), and its apply changes nothing. Anything in either plan means the move isn't finished: find out why first.

If it was closed without being applied, propose it again (once `console_vm` names `platform`, the task finds `legacy/platform` from the audit log):

```sh
docker exec $(docker ps -qf label=role=web | head -1) bin/rails runner 'p ConsoleMove.new(name: "console", target: "platform").propose_tidy!(actor: ConsoleMove.actor(ENV["ACTOR"])).id'
```

Then move the console's notes from `tf-config/projects/platform/README.md` to `platform`'s tenant page. `legacy/platform` is empty, and LEGACY-TENANT-DELETE can delete it.

## Rollback

From your laptop, at the stopping point you reached. Afterwards, start the worker and lift the pause (step 10.2) if they're stopped, and run step 11's checks.

**A. The pull request is open.** Close it, and lift the pause:

```sh
ssh "$C" "docker exec $WEB bin/rails runner 'p DeployPause.resume!'"
```

**B. Merged, and the target's state holds nothing of `console`.** That includes a target apply that failed before importing anything: `terraform -chdir=tf-config/tenants/platform state list | grep '^module.console\.'` prints nothing.

1. Revert the merge on GitHub (**Revert** on the pull request), and merge the revert once Infra CI passes. Every file is back as it was, the access file included.
2. On main, plan all three roots with `tf-config/bin/tf`. Each must show "No changes."

**C. The target's apply failed part way, the card still on Protected Network** (the host client shows Network adapter 1 on Protected Network). The target's state may hold the import, which `legacy/platform`'s state also holds. This is the console's Abandon (owner, 2026-12-13), by hand, since the console can't run it on itself: `terraform state rm` of exactly the import addresses the target's state holds, and nothing else.

1. List what it holds:
   ```sh
   terraform -chdir=tf-config/tenants/platform state list | grep '^module.console\.'
   ```
2. Remove each of the two import addresses it lists, and only those. `grep -Fx` keeps the exact addresses `state list` printed, and the loop works on macOS's shell and on Linux:
   ```sh
   T=tf-config/tenants/platform
   terraform -chdir=$T state list | grep -Fx -e 'module.console.vsphere_virtual_machine.this' -e 'module.console.cloudflare_record.this[0]' |
     while IFS= read -r a; do terraform -chdir=$T state rm -lock-timeout=5m "$a"; done
   ```
   `state list` then prints nothing under `module.console`. Nothing in vSphere or Cloudflare changes: `state rm` only forgets.
3. Then B.

**D. The target's apply finished, the source's not.** The VM is in both states, its card on `t_platform`. Going on with step 8.2 is usually simpler. To go back:

1. Put the card back. In the host client, `console` → **Edit settings** → **Network adapter 1** → **Protected Network** → **Save**. Then **Actions → Guest OS → Restart**, and check it has its old address again (Kea's reservation), and `dig +short console-vm.hostilecity.net` gives it: the record hasn't changed yet.
2. Then C, steps 1 to 3.

**E. The source forgot it** (step 8.2 ran). The VM is in `platform`'s state alone, so neither a revert nor `state rm` takes it back. Going on is the way, and step 11's failures should be fixed toward it. To go back anyway, reverse the move by hand with a second pull request:

1. Put the card back and restart, as in D.1. If step 9 ran, the record still gives the new address: the plans below fix it.
2. If step 10 ran: pause runs and stop the worker, as in steps 5 and 6. Reject the tidy change on its page, then move the records back, on the console VM:
   ```sh
   docker exec -e ACTOR=<your operator email> $(docker ps -qf label=role=web | head -1) bin/rails 'tenants:move_records_back[console,platform]'
   ```
   It moves the instance row, services, backup policy and history back to `legacy/platform`, records the console's access file as it was before the move (the revert below puts it back on main), and audits it as "Move by hand recorded", from `platform` to `legacy/platform`.
3. On a new branch from main, revert the move's merge commit (`git revert -m 1 <merge sha>`), then add the reverse move's files from step 5.6:
   ```sh
   cp "$M/reverse/import_console.tf" tf-config/projects/platform/
   cp "$M/reverse/removed_console.tf" tf-config/tenants/platform/
   ```
   Open the pull request, and merge it once Infra CI passes. If they aren't already, pause runs and stop the worker, as in steps 5 and 6.
4. Pull main and init the three roots, as in step 7.2. Save and read the three plans as in step 7, the other way round: `legacy/platform` imports both (its card already on Protected Network, so only the record's `content` and `allow_overwrite` change), `platform` forgets both, the network project moves the egress rules back. No `disk` change. Apply them in that order, as in step 8.
5. Plan `legacy/platform`'s record alone, as in step 9.3 with `platform` in place of `tenants/platform`: it must show "No changes." now. Flush Unbound and check with `dig`, as in step 9.
6. A third pull request deletes `tf-config/projects/platform/import_console.tf` and `tf-config/tenants/platform/removed_console.tf`. Both plans must show "No changes." Then start the worker and lift the pause.

**If the VM itself is broken,** revert to the step 4 snapshot in the host client. Then do whichever of B to E you reached, so Terraform's states and the DNS record match the VM again. A snapshot taken before the move also predates any database writes since; the step 4 dump is the record of those.

## Dry run

Before the real move, run this runbook's Terraform steps (7 to 9, and C's `state rm`) on a throwaway VM standing in for the console, with TENANT-MOVE's kit in `tf-config/test-moves/` ([its runbook](tenant-move-spike.md)), and attach the log to issue #242. The owner reviews this runbook and the log before the window.
