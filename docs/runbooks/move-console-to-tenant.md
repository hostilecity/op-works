# Move the console's instance into a tenant (CONSOLE-MOVE-RUNBOOK)

**Done on 2026-12-23:** the console is in `op-works`, at `10.27.192.19`. Two things that the real run showed are corrected below: how the target's apply ends (step 8), and Deploy turned off for the window (step 5). What comes next is [break-out-lb.md](break-out-lb.md).

The console moves every other instance into a tenant from the instance's **Settings** tab (**Tenant**, **Move**; TENANT-MOVE, [ADR 0023](../decisions/0023-tenants-own-roots-cross-state-moves.md) point 5). Its own instance is different: the worker that would run the move runs on it. Step 1 of a move switches the VM's network card, which cuts the worker off from ESXi, OPNsense, GitHub and the state bucket in the middle of its own run, and the restart ends it. So the owner decided (2026-12-12, ADR 0021 section 4; again 2026-12-13, ADR 0023 point 5) that it moves **by hand, with this runbook**. The console's Settings tab says "Runs this console: move it by hand" and links here.

It's the move the console runs for any other instance, across Terraform states, done from your laptop with `tf-config/bin/tf`:

- `console` leaves legacy tenant `legacy/platform` (root `tf-config/projects/platform`, state `projects/platform`) for the new tenant `op-works` (root `tf-config/tenants/op-works`, state `tenants/op-works`; owner, 2026-12-23).
- **The same files,** written by the console's own generator (`bin/rails tenants:move_files`), so nothing is typed by hand:
  - `tf-config/tenants/op-works/instance_console.tf`: the VM in the one VM shape (VM-ONE-SHAPE), on the tenant's port group, with `disk_label = "Hard disk 1"` and its `dns_zone`;
  - `tf-config/tenants/op-works/import_console.tf`: the import of the VM and of its DNS record;
  - `tf-config/tenants/op-works/instance_console.services.yml`, moved unchanged;
  - `tf-config/projects/platform/removed_console.tf`: forget `module.console`, destroying nothing.

  The console has no access file of its own (the access files on main are tenants', `access_tenant_<name>.tf`), so the move writes none, and the network project's plan shows "No changes." Its outbound rules are `op-works`'s, made on the tenant's **Access** tab before the move (step 1), since outbound rules are tenant-wide (ACCESS-PORTS).
- **The same applies, in the same order,** each from a saved plan you read first: the target (the import and the card), the source (the forget), the network project (nothing to do), then the restart, the address and the DNS record.
- **The same records.** `bin/rails tenants:move_records` moves the console's instance row (its exposed ports with it), services, backup policy and history, service checks, sizes and PostgreSQL reads to the tenant, as a move's step 5 does, and proposes the tidy change.
- **A tenant of its own.** `op-works` holds the console alone, so the worker's outbound reach (ESXi, OPNsense's API, SSH into every network) is nobody else's. A tenant's outbound rules are one set for all its instances.

The VM keeps its disk, its image and its CIS-aligned settings: only its network card, its address and the roots that hold it change.

**Timing:** about two hours, most of it preparation, plus the time step 1's change takes beforehand. The console is down for 15–20 minutes, from the target's apply to the Docker check after the restart.

## Two names, never mixed up

| | The old tenant | **The new one** |
|---|---|---|
| In the console | platform (Legacy) | **op-works** |
| Its folder, for `terraform -chdir=` | `tf-config/projects/platform` | **`tf-config/tenants/op-works`** |
| For `tf-config/bin/tf` | `platform` | **`tenants/op-works`** |
| Its state in the bucket | `projects/platform` | **`tenants/op-works`** |
| Its port group in ESXi | `Protected Network` | **`t_op_works`**, with underscores |
| Ansible's group | `tenant_legacy_platform` | **`tenant_op_works`**, with underscores |
| Its interface in OPNsense | `lan` | **`opt9`**, described `t_op_works` |
| Its network | `10.27.0.0/24` | **`10.27.192.16/28`**, on VLAN 2702 |
| Its gateway | OPNsense's address on `lan` | **`10.27.192.17`** |
| The console's address | The one it has today | **one of `10.27.192.18` to `10.27.192.30`** |
| Its rules in OPNsense | None of the console's own | **`opw t_op_works …`**, and `opw op-works …` for those from its Access tab |

`op-works` alone is also this repository, and part of the console's own names (`op-works-console`, `op-works-deploy`): those don't change.

## In order

Each line is done before the next is started. Days may pass between them, up to the last.

- [ ] #369 (Kea) is applied, and `tf-config/bin/tf network plan` says "No changes."
- [ ] #488 is merged, and its Deploy is green.
- [x] Tenant `op-works` is made (changes #79 and #80, 2026-12-23). Before the window, look again that it's ready and has no instances ([What must be true](#what-must-be-true)).
- [ ] The aliases are in OPNsense and list addresses, and the outbound rules are applied ([step 1](#1-the-outbound-rules-the-console-needs-from-op-works)).
- [ ] `op-works` is in `tenant_management`, applied ([step 3](#3-let-the-worker-ssh-into-tenants-from-its-new-place)).
- [ ] **The outbound test passed** from a throwaway instance, which is retired again ([the test](#the-outbound-test)).
- [ ] **Two clear hours,** and only then the window: step 4 on.

## Two facts about today's network that shape this runbook

- **The legacy protected /24 (`10.27.0.0/24`, OPNsense's `lan`) still has OPNsense's default "allow LAN to any" rule.** It passes anything that starts on that /24, to every tenant, whatever the console's rules say: the console's rules live in **Firewall → Automation → Filter** and never remove an interface tab's own rules ([console-setup.md](console-setup.md)). So:
  - **Before the move,** the console, on that /24, reaches everything through that rule. None of `op-works`'s outbound rules is exercised until the console has its address in `op-works`: a missing one shows only in [the outbound test](#the-outbound-test), or after the move, when it's too late.
  - **After the move,** lb's tunnel (cloudflared), the deploy runner's SSH and Kamal, image builds' preseed fetch, and you on any host of that /24 still reach the console, through that rule rather than any rule of `op-works`'s. That's why this runbook adds no inbound rule to `op-works`.
  - **Traffic from `op-works` is the other way round:** it starts on `op-works`'s interface, so the console reaches ESXi, OPNsense, fleet-cmdb and the legacy /24s only through `op-works`'s outbound rules.
- **`op-works` is protected: no web egress (ADR 0024).** Protected and private tenants have no built-in HTTP/HTTPS to the internet and no private-range block, only their explicit outbound rules, DNS to their gateway, time, the baseline and SSH from management. Every host the console reaches, on the internet or in the homelab, needs an outbound rule to an OPNsense alias (step 1).

## The stopping points

Each step ends at a point you can roll back from. [Rollback](#rollback) has the way back from each.

| After | Where the console is | The way back |
|---|---|---|
| **A.** The pull request is open (step 5) | Unchanged, runs paused | Close it |
| **B.** The pull request is merged (step 7) | Unchanged, in `legacy/platform`'s state alone | Revert it |
| **C.** The target's apply failed part way (step 8.1) | Its card still on Protected Network; part or all of it imported into `op-works`'s state too | `state rm` of the import addresses, then revert |
| **D.** The target's apply finished (step 8.1) | In both states, its card on `t_op_works`, cut off | Card back, `state rm` of the import addresses, then revert. Or go on |
| **E.** The source's apply finished (step 8.2) | In `op-works`'s state alone | Go on. Or reverse it with a second pull request |

## How you keep access during the move

The console's pages come through the Cloudflare tunnel (cloudflared on lb). They're gone from the target's apply (step 8.1) until the DNS record, Unbound and cloudflared have the new address (step 9). Have these ready before step 6:

- **ESXi's host client,** over the VPN: the restart, the VM's console window (log in there if SSH fails), and its network adapter for a rollback. The move doesn't change ESXi's management address.
- **OPNsense's GUI,** for Kea's leases, Unbound and the rules. The move doesn't change it.
- **SSH to the console VM.** Before the move, as you do today (`C` below). After the restart, at its new address, `10.27.192.18` to `10.27.192.30`:
  - from a host on the legacy protected /24, which reaches every tenant through the LAN rule above: `ssh -J "$J" engineer@<new address>`;
  - from the VPN directly only if your VPN interface's rules in OPNsense pass traffic to `10.27.192.16/28`. The console never writes rules on the VPN interface; if you're not sure, use the jump.
- **Your laptop** for every Terraform step. Never the console VM or a shell in its containers.

## Before you start

### What must be true

- **lb, and the deploy runner if it's a VM of its own, are still on the legacy protected /24** (on main today: `tf-config/projects/platform/instance_lb.tf`, `network_id = module.placement.network_ids.protected`). The tunnel then reaches the console in `op-works` through the LAN rule, with no rule of `op-works`'s. **If lb has already left that /24, stop:** lb's tunnel would need an inbound rule into `op-works` that targets the console's HTTPS, which can only be added once the console is in `op-works`, through the console's pages, which come through that tunnel. This runbook doesn't cover that order.
- **Instances still on legacy /24s** stay where they are, and step 1 gives the worker SSH to them. On main (2026-12-23) that's lb alone, on the protected /24: the others are in tenants, reached through `tenant_management` (step 3). `legacy/platform`'s spike VMs, on the public /24, exist only while they're switched on.
- **The target tenant exists and holds nothing.** It was made on 2026-12-23, protected (below), by changes #79 and #80. Its page must show it ready, with VLAN 2702, `10.27.192.16/28` and `opt9`, and no instances; `tf-config/tenants/op-works/` must be on main with `backend.tf`, `providers.tf`, `variables.tf` and its provider lock.
- **The console's instance file is in the generated form and the one VM shape:** `tf-config/projects/platform/instance_console.tf` has the generated header, `source = "../../modules/vm"`, `disk_label = "Hard disk 1"` and `dns_zone = "hostilecity.net"`. `legacy/platform`'s state holds the VM at `module.console.vsphere_virtual_machine.this` and its record at `module.console.cloudflare_record.this[0]` (step 5.1 checks).
- **The console's guest takes its address from DHCP.** On the console VM, `ip -4 addr show` lists its address as `dynamic`, and its network configuration (`/etc/network/interfaces`, netplan or systemd-networkd) says `dhcp`. If it's static, switch it to DHCP and reboot before the window, while it's still on the protected /24. Its Kea reservation on the protected /24 (from the DHCP move) keeps its address there. It doesn't follow it into the tenant, and it's what a rollback comes back to: note it in OPNsense, **Services → Kea DHCP → Kea DHCPv4**, Reservations.
- **#369 (Kea) is applied** (owner, 2026-12-23), and the network project's plan is clean: step 3 and step 7 want no other change in it. #369 also takes the search domain `hostilecity.local` away from instances in tenants: check that the **ESXi host** and **OPNsense** integrations have an address or a full name, never a short one such as `rack`.
- **Nothing else is in flight.** On the console:
  - **Overview → Waiting for you** lists nothing on `legacy/platform`, `op-works` or the network project, and no move holds any of them. Step 5's task refuses otherwise.
  - **Activity → Runs** shows nothing queued or running.
  - **Other tenants:** finish a rename, an access rule, a move, or a tenant being made or deleted first: each changes the network project. A request, or a change of services, in another tenant harms nothing: finish it, or leave it waiting. Approved between steps 5 and 10, it only waits, and may then ask for your approval again because main moved.
  - No console change is merged and not deployed: the last **Deploy** on main succeeded at main's head. A Deploy in the window would start the worker you stopped, and deploy to the old address.
- **The network project is applied:** a plan of it from main shows "No changes." (step 3 runs one).
- **A maintenance window** of two hours, with no other work on the console. Merge nothing else to main from step 5 to step 10, and turn Deploy off (step 5), so that a merge can't start one.
- **Your laptop** has:
  - a checkout of op-works, Terraform 1.17.3, `jq` and `dig`;
  - the credentials `tf-config/bin/tf` uses: `tf-config/terraform.tfvars` (vSphere, Cloudflare, OPNsense) and the state bucket's;
  - the VPN to ESXi and OPNsense, and SSH to the console VM.

Set these in the shell you'll use throughout, from the checkout's top. Keep the laptop on power, with sleep turned off, from step 7 to step 9: a laptop that sleeps mid-apply leaves the state locked and the apply's result in a local file (step 8, "If an apply is cut off").

**First, the line for your shell.** A Mac's is zsh. Without it, zsh takes the `!` in some commands below for your history, and the comments after `#` for part of the command. Type it again in each new window, with the variables:

```sh
setopt no_bang_hist interactive_comments
```

In bash it's `set +H` instead. Then, in either:

```sh
M=~/console-move; mkdir -p "$M"; chmod 700 "$M"   # saved plans, state backups and the patch: never in the checkout, they hold credentials
C=engineer@console-vm.hostilecity.net             # how you SSH to the console VM now
J=engineer@lb.hostilecity.net                     # lb, to jump through once the console has moved
WEB='$(docker ps -qf label=role=web | head -1)'   # the console's web container, worked out on the VM
WRK='$(docker ps -qf label=role=worker | head -1)'
```

**Rebuild records.** Any plan of `platform` or `tenants/op-works` below may also create or forget a `terraform_data.rebuild`, of the console or of lb. It's a note Terraform keeps in its own state (VOLUME-REBUILD): nothing in ESXi changes. Where a step says "nothing else" or "No changes.", these don't count, and a summary may count one or two more to add or forget.

And these helpers, which steps 3, 7 and 9 use to read a saved plan. `touched` lists every resource a plan touches; `changed` the top-level attributes each in-place update changes, leaving out what's only known after the apply (as the console's move check reads them: `MoveCheck#beyond_network` and `record_beyond`); `disks` counts the VMs whose `disk` changes, or that are destroyed or replaced:

```sh
touched() { terraform -chdir="$1" show -json "$2" | jq -r '.resource_changes[] | select(.change.actions != ["no-op"] or .change.importing) | "\(.change.actions | join("+"))\(if .change.importing then " (import \(.change.importing.id))" else "" end) \(.address)"'; }
changed() { terraform -chdir="$1" show -json "$2" | jq -c '.resource_changes[] | select(.change.actions == ["update"]) | .change as $c | {a: .address, k: [([$c.before, $c.after] | map(keys) | add | unique[]) as $k | select($c.before[$k] != $c.after[$k] and ($c.after_unknown[$k] // false) != true) | $k]}'; }
disks() { terraform -chdir="$1" show -json "$2" | jq '[.resource_changes[] | select(.type == "vsphere_virtual_machine") | .change | select((.actions | index("delete")) or (.before != null and .after != null and .before.disk != .after.disk))] | length'; }
```

### The tenant's posture: protected

`op-works` is **Protected** (owner, 2026-12-23). The console needs inbound from lb's tunnel and the deploy runner: on the legacy protected /24 today, and in a public tenant of lb's own once that's done (ADR 0024 section 5). A protected tenant takes grants from any tenant and from the legacy /24s, never from the internet. A private tenant takes grants only from protected tenants, so it would refuse anything on a legacy /24 and lb in a public tenant. A public tenant would add HTTP and HTTPS to anywhere on the internet, and could take port forwards, for the instance that holds the ESXi, OPNsense and Cloudflare credentials. Protected's cost is step 1's explicit outbound list.

### 1. The outbound rules the console needs from `op-works`

Each row is an outbound rule on `op-works`'s **Access** tab, to an OPNsense alias: an outbound rule's destination is an alias or another instance's exposed port, and it takes one port or range. The aliases marked "exists" are already in OPNsense, made for tenant `shadetree` (its rules are in `tf-config/projects/network/access_tenant_shadetree.tf`): reuse them. DNS to `op-works`'s gateway and time are built in.

**On the internet (443/TCP unless it says otherwise):**

| Destination | What uses it | Alias |
|---|---|---|
| Google: `storage.googleapis.com`, `oauth2.googleapis.com`, `www.googleapis.com` | **Every plan and apply** (Terraform's state bucket is GCS); the Backup bucket's checks, backups and restores; **operator sign-in** (the web role exchanges Google's code and reads the user, server side); the console VM's own backups, if it has a backup policy | `Google_IPv4_Ranges` (exists): URL Table in JSON format of `https://www.gstatic.com/ipranges/goog.json`, path `.prefixes[].ipv4Prefix` |
| GitHub's API and git: `api.github.com`, `github.com` | Every run's clone, the console's pushes and pull requests, the GitHub integration's test; the fleet agent's release list (fleet-cmdb's `agent-v` tags), read by the install dialog, Request instance and each image build | New, for example `GitHub_api` and `GitHub_git`: URL Table in JSON format of `https://api.github.com/meta`, paths `.api[]` and `.git[]` |
| GHCR: `ghcr.io` | Every Deploy: Kamal on the console VM pulls the console's image. The Docker tab asks it about once a day whether an image has a newer build | `GHCR` (exists): `https://api.github.com/meta`, path `.packages[]` |
| GitHub's content hosts: `pkg-containers.githubusercontent.com`, `raw.githubusercontent.com`, `release-assets.githubusercontent.com` (release downloads) | GHCR's image layers, a separate range from GHCR's API; Packer's vsphere plugin, if it isn't in the worker's cache yet | `GitHub_content` (exists): `185.199.108.0/22` |
| Cloudflare's API: `api.cloudflare.com` | Every tenant root's plan (the DNS records); the Cloudflare integration's test | `Cloudflare` (exists), if it holds Cloudflare's IP ranges: check its content in **Firewall → Aliases** |
| Debian: `deb.debian.org`, **80/TCP** | The console VM's apt and unattended-upgrades, and the docker and postgres roles' packages | `Debian` (exists). The console VM was imported, not built from the image: check its sources (below) and add any other host they name, such as `security.debian.org` |
| Docker's apt: `download.docker.com` | docker-ce updates on the console VM (the docker role) | `Docker_apt` (exists) |
| Docker Hub: `registry-1.docker.io`, `auth.docker.io`, and its layers from `production.cloudflare.docker.com` or `production.cloudfront.docker.com` | Only when an image isn't on the VM yet: `postgres:17` (the postgres role), `busybox` (the preseed accessory), kamal-proxy's. And about once a day for each image, whether it has a newer build (the Docker tab; nothing breaks without it) | `Docker_Hub` (exists) |
| Debian's ISOs: `cdimage.debian.org` | Image builds: the worker reads `SHA256SUMS` and downloads the netinst ISO | New host alias |
| Ubuntu's ISOs: `releases.ubuntu.com` | Ubuntu image builds, once they are on (UBI-TEMPLATE): the worker reads `SHA256SUMS` and its signature, and downloads the server ISO | New host alias, not needed before that |
| HashiCorp: `registry.terraform.io`, `releases.hashicorp.com` | **Needed.** Each Terraform provider version the worker doesn't have yet, once: then it keeps it (`storage/terraform-providers`) and plans need no registry. A provider that isn't HashiCorp's, such as Cloudflare's or OPNsense's, is listed by the same registry and downloaded from `github.com` and `release-assets.githubusercontent.com` | New host alias with both names. GitHub's are in the rows above |
| Sentry's ingest host | Error reports, only if `SENTRY_DSN` is set (below) | `Sentry` (exists), if it's the same host |
| `SMTP_ADDRESS`, on `SMTP_PORT` (587 by default) | Alert mail (the worker) | The relay's alias. `AWS_SES_SMTP_USE2` (exists, 587) only if `SMTP_ADDRESS` is that relay |

**In the homelab:**

| Destination | Port | What uses it | Alias |
|---|---|---|---|
| ESXi's management address | 443/TCP | Terraform, guest restarts and addresses, OVA uploads for new instances, Packer's builds, test boots | New, for example `homelab_mgmt`, with OPNsense's address |
| OPNsense's API: the address the OPNsense integration uses | 443/TCP, or the GUI's port | The network project's plans and applies, alias sync, interface assignments | The same `homelab_mgmt` |
| fleet-cmdb, by its private name (the fleet-cmdb integration's URL), in its own tenant | 443/TCP | Its operator API: pre-registering and retiring hosts, its test, release manifests; and the console VM's own fleet agent (`tenant_baseline` has no fleet entry today) | Not an alias: **An instance's exposed port**, fleet-cmdb's HTTPS. The rule is written in that tenant's file, as its inbound rule from `op-works` |
| The legacy public /24, `10.28.0.0/24` | 22/TCP | Services, **Check now**, PostgreSQL reads and backups, sizes, only if an instance is still on it (none on main today) | New network alias, if needed, for example `legacy_public` |
| The legacy protected /24, `10.27.0.0/24` | 22/TCP | Packer's SSH into each build VM and the test boot's checks (both boot on Protected Network: `images/debian13.pkr.hcl`, `tf-config/test-boot`); services and checks on lb and the runner | New network alias, for example `legacy_protected` |
| The legacy private /24, `10.29.0.0/24` | 22/TCP | The same, only if an instance is still on it | New network alias, if needed |
| Every tenant's /28 | 22/TCP | Ansible and checks on instances in tenants | Not an outbound rule: `tenant_management` (step 3) |

Read the values you need from the console VM before you make the aliases:

```sh
ssh "$C" "docker exec $WRK printenv SMTP_ADDRESS SMTP_PORT"
ssh "$C" "docker exec $WEB sh -c 'printenv SENTRY_DSN | sed -E \"s|^[a-z]+://[^@]*@||; s|/.*||\"'"   # the ingest host only, never the key
ssh "$C" "grep -rhE '^(deb|URIs:)' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null"
```

ESXi's address is the **ESXi host** integration's server (**Settings → Integrations**), OPNsense's the **OPNsense** integration's URL, fleet-cmdb's the **fleet-cmdb** integration's URL (`dig +short` its name).

1. **Make the aliases** in OPNsense (**Firewall → Aliases**). Don't start their names with `opw_`. A URL Table alias fills only once OPNsense has fetched it: check each lists addresses (**Firewall → Diagnostics → Aliases**). Check also that OPNsense's GUI listens on the address in `homelab_mgmt` (**System → Settings → Administration → Listen interfaces**: "All", or one that includes that address's interface), since the console now reaches it across interfaces.
2. On `op-works`'s page, open the **Access** tab and press **Sync now** (beside "Aliases synced from OPNsense … ago"), so the new aliases are listed.
3. Under **Outbound rules**, press **Add outbound rule** for each row: destination type **OPNsense alias**, the alias, its port, **TCP**, and a note such as "the console's worker" (for fleet-cmdb, **An instance's exposed port**). The first opens a change (**Open change**); each next one says **Add to change #N**. On the change's page, approve it (**Approve and apply**) once its plan only adds `opw op-works egress …` filter rules, and fleet-cmdb's rule.
4. **Check:** OPNsense's **Firewall → Automation → Filter** lists one `opw op-works egress <id> to <alias>` rule per row, on `op-works`'s interface, sequence 5000, and one `opw <fleet-cmdb's tenant> rule …` for fleet-cmdb. `tf-config/projects/network/access_tenant_op-works.tf` is on main.

They change nothing anyone reaches today: `op-works` holds no instance yet.

### 2. Inbound: nothing to add

While lb, the runner and image builds' VMs are on the legacy protected /24, they reach the console in `op-works` through that /24's allow-all rule:

- **lb's tunnel** to the console's HTTPS (kamal-proxy, 443);
- **the deploy runner's** SSH and Kamal;
- **image builds' preseed fetch,** from the build VM to `IMAGE_BUILD_HTTP`'s port. If builds are in a tenant already (`IMAGE_BUILD_NETWORK`), this /24's rule doesn't cover them: after the move, change their rule as [image-tenant.md](image-tenant.md), step 2 says.

So `op-works`'s **Access** tab needs no inbound rule for the move, and the console needs no exposed port on its **Network** card.

### 3. Let the worker SSH into tenants from its new place

`tenant_management` in `tf-config/projects/network/networks.auto.tfvars` lists where SSH into every tenant comes from. It's hand-written: the console doesn't change it. #495 adds `op-works` beside `legacy_protected`:

```
tenant_management = {
  legacy_protected = { interface = "lan", net = "10.27.0.0/24" }
  op-works         = { interface = "opt9", net = "10.27.192.16/28" }
}
```

Merge it once Infra CI passes. Then, from your laptop on main, with the helpers from "Before you start" defined in your shell:

```sh
tf-config/bin/tf network init -input=false
tf-config/bin/tf network plan -out="$M/mgmt.tfplan"
touched tf-config/projects/network "$M/mgmt.tfplan"; changed tf-config/projects/network "$M/mgmt.tfplan"
terraform -chdir=tf-config/projects/network apply "$M/mgmt.tfplan"
```

The plan must only add `module.tenant["<key>"].opnsense_firewall_filter.ssh_from_management["op-works"]`, one for each of the five tenants (`op-works` itself too), on `opt9`, and `changed` prints nothing. Anything else means main's network project wasn't applied: stop and find out why. Keep `legacy_protected`: the deploy runner, and you through it, reach tenants from there.

**Check:** **Firewall → Automation → Filter** lists `opw t_<tenant> ssh from op-works` for each tenant.

### The outbound test

**Required, before the window.** The console can't reach anything `op-works`'s rules leave out, and after the move it may not be able to add the rule either. So try every rule from an instance that doesn't matter:

1. **Request instance** on `op-works`'s page: any name, the smallest size, no services. Approve it.
2. Sign in to it through lb: `ssh -J "$J" engineer@<its address>`.
3. **On your laptop,** print the lines only your settings know: mail, Sentry, ESXi, OPNsense and fleet-cmdb. No key is among them:

   ```sh
   ssh "$C" "docker exec $WRK bin/rails runner 'at = ->(url) { u = URI(url.to_s); [ u.host, u.port ].join(%q(:)) if u.host }; set = ->(key) { Integration.for(key).settings }; puts [ ENV[%q(SMTP_ADDRESS)].presence && [ ENV[%q(SMTP_ADDRESS)], ENV.fetch(%q(SMTP_PORT), %q(587)) ].join(%q(:)), at.(ENV[%q(SENTRY_DSN)]), set.(:vsphere)[%q(server)].presence && at.(%q(https://) + set.(:vsphere)[%q(server)]), at.(set.(:opnsense)[%q(url)]), at.(set.(:fleet_cmdb)[%q(url)]) ].compact'"
   ```

   It should print five lines, `<name or address>:<port>`: four without Sentry. Fewer means that setting is empty.
4. **On the throwaway instance,** put those lines where it says, and run this. It works in the instance's shell, not your Mac's:

   ```sh
   targets='
   storage.googleapis.com:443 oauth2.googleapis.com:443 www.googleapis.com:443
   api.github.com:443 github.com:443 ghcr.io:443 pkg-containers.githubusercontent.com:443 raw.githubusercontent.com:443
   api.cloudflare.com:443 deb.debian.org:80 download.docker.com:443 registry-1.docker.io:443 auth.docker.io:443
   production.cloudflare.docker.com:443 production.cloudfront.docker.com:443 cdimage.debian.org:443
   registry.terraform.io:443 releases.hashicorp.com:443 release-assets.githubusercontent.com:443
   lb.hostilecity.net:22
   shadetree-vm.hostilecity.net:22
   PUT-THE-PRINTED-LINES-HERE
   '
   for t in $targets; do
     h=${t%:*}
     if ! getent ahostsv4 "$h" >/dev/null; then echo "FAIL $t (no address)"
     elif timeout 5 bash -c "</dev/tcp/$h/${t##*:}" 2>/dev/null; then echo "ok   $t"
     else echo "FAIL $t"; fi
   done
   curl -4sIL --max-time 20 https://cdimage.debian.org/cdimage/release/current/amd64/iso-cd/SHA256SUMS | grep -iE '^(HTTP|location)'
   ```

   Add to the list, with its port, every other host that step 1's apt command printed.
5. **Every line must say `ok`.** The last command must end in `HTTP/2 200` (or `HTTP/1.1 200`). Debian may send large files on to a mirror: a `location:` line names it.

   | It says | It means |
   |---|---|
   | `FAIL` on everything | The tenant itself: its rules aren't applied, or its VLAN has no way out |
   | `(no address)` on everything | DNS: the instance doesn't reach the tenant's gateway on 53 |
   | `(no address)` on one | That name is wrong, or OPNsense's resolver doesn't know it |
   | `FAIL` on an internet host | Its row in step 1: no rule, the wrong port, or an alias that is empty or has other addresses. Look at **Firewall → Diagnostics → Aliases** |
   | `FAIL` on ESXi or OPNsense | `homelab_mgmt` lacks the address, or OPNsense's page doesn't listen on it |
   | `FAIL` on fleet-cmdb | The rule to its exposed port isn't applied |
   | `FAIL` on lb | The alias for the legacy protected network, port 22 |
   | `FAIL` on shadetree | `tenant_management` (step 3) isn't applied |
   | The last command names a mirror and doesn't reach 200 | Add the mirror's name to the alias for `cdimage.debian.org` |

   Fix what fails, wait a minute for the alias to fill, and run it again until all pass.
6. **Retire it** from its Settings tab, and approve that. **Check:** `op-works`'s page shows no instances again, and nothing is waiting for you on it.

An `ok` says only that the port answers. Sign-ins and credentials are checked after the move (step 11).

### 4. Back up

- **The database,** on the console VM. Its PostgreSQL container is named `postgres`:
  ```sh
  ssh "$C" "docker exec postgres pg_dumpall -U postgres | gzip" > "$M/console-db.sql.gz"
  gunzip -t "$M/console-db.sql.gz" && ls -l "$M/console-db.sql.gz"
  ```
  If `console` has a backup policy, **Back up now** on its **PostgreSQL** tab takes one to the Backup bucket too; **Check backups now** shows it.
- **The VM:** take a snapshot of `console` in the host client (**Actions → Snapshots → Take snapshot**). Leave "Snapshot the virtual machine's memory" off. **Then check that Terraform still reads its disk the same,** since nobody has imported an instance that has a snapshot:
  ```sh
  tf-config/bin/tf platform init -input=false && tf-config/bin/tf platform plan -out="$M/snapshot.tfplan"
  touched tf-config/projects/platform "$M/snapshot.tfplan"; disks tf-config/projects/platform "$M/snapshot.tfplan"
  ```
  `touched` may print only rebuild records, and `disks` must print `0`. An error about the disk, or anything else: delete the snapshot and go on without one. The move never touches the disk, and the dump above has the records.
- **The three states,** from your laptop on main:
  ```sh
  tf-config/bin/tf platform init -input=false
  tf-config/bin/tf platform state pull > "$M/projects-platform.tfstate"
  tf-config/bin/tf tenants/op-works init -input=false
  tf-config/bin/tf tenants/op-works state pull > "$M/tenants-op-works.tfstate"
  tf-config/bin/tf network init -input=false
  tf-config/bin/tf network state pull > "$M/projects-network.tfstate"
  ```
  The second holds no instance.

## Write the files (the console still up)

### 5. Write them with the console's generator, and open the pull request

The window starts here. **Turn Deploy off,** so that no merge starts the worker you stop, or deploys to the old address:

```sh
gh workflow disable deploy.yml
gh workflow list --all | grep Deploy             # disabled_manually
gh run list --workflow deploy.yml --limit 3      # wait for one that is still going
```

Step 12 turns it on again. Then pause runs, as a deploy does, so no run changes these roots while the files are written and reviewed. It refuses while an apply, an image build or anything else that changes infrastructure is running: wait, and run it again.

```sh
ssh "$C" "docker exec $WEB bin/rails runner 'r = DeployPause.pause!(revision: %q(console-move)); puts r.paused ? %q(Paused.) : %q(Busy: runs ) + r.busy.map(&:id).join(%q(, ))'"
```

It prints `Paused.` Queued runs wait while it holds. It lifts itself after the worker's stop timeout plus 30 minutes (3 hours 30 by default), so if the review takes longer, run it again.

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
3. **The files.** The task checks everything a move from the Settings tab checks, but the console's own refusal: `op-works` ready with its root written and room, nothing open or held on the three roots, the instance file in the one shape, one disk, its services file as the console wrote it, no rule of its tenant targeting it and no rule anywhere from it, no tidy change open for `console`. Then it writes the files with the generator a move's propose run uses, into `/tmp/move`:
   ```sh
   ssh "$C" "docker exec -e ROOT=/tmp/move -e RECORD_ID=$RECORD_ID $WEB bin/rails 'tenants:move_files[console,op-works]'"
   ```
   It prints each file it wrote or deleted:
   ```
   Created tf-config/tenants/op-works/instance_console.tf
   Created tf-config/tenants/op-works/import_console.tf
   Created tf-config/tenants/op-works/instance_console.services.yml
   Deleted tf-config/projects/platform/instance_console.tf
   Deleted tf-config/projects/platform/instance_console.services.yml
   Created tf-config/projects/platform/removed_console.tf
   ```
   No access file: the console has none. `Refused: ...` means the task stopped before writing, or partway on a file it won't overwrite: fix what it says, then run 2 and 3 again. Step 2 starts `/tmp/move` afresh from main, so nothing from the refused run is kept.
4. **Bring them back** as a patch, and apply it on a new branch:
   ```sh
   ssh "$C" "docker exec $WEB sh -c 'cd /tmp/move && git add -A && git diff --cached --binary'" > "$M/files.patch"
   git switch -c console-move origin/main
   git apply --index "$M/files.patch"
   git status --short
   ```
5. **Read the diff.** `git diff --cached -M` must show:
   - `instance_console.tf` renamed into `tf-config/tenants/op-works/`, its module changing in one line only: `network_id` from `module.placement.network_ids.protected` to `module.placement.tenant_network_id`. `disk_label = "Hard disk 1"`, `dns_zone = "hostilecity.net"` and `fleet_agent = true` are as they were. Its checksum line changes too.
   - `instance_console.services.yml` renamed, unchanged.
   - `import_console.tf`, new: `module.console.vsphere_virtual_machine.this` from `"/ha-datacenter/vm/console"`, and `module.console.cloudflare_record.this[0]` from `$RECORD_ID`.
   - `removed_console.tf`, new: `from = module.console`, with `destroy = false`.
   - Nothing under `tf-config/projects/network/`.
6. **Save the reverse move's files** for stopping point E, while the console is easy to reach. They're the same two files the other way round, from the same generator:
   ```sh
   mkdir -p "$M/reverse"
   ssh "$C" "docker exec -e RECORD_ID=$RECORD_ID $WEB bin/rails runner 'print Generated::MoveFiles::ImportFile.new(tenant: %q(legacy/platform), name: %q(console), record_id: ENV.fetch(%q(RECORD_ID))).content'" > "$M/reverse/import_console.tf"
   ssh "$C" "docker exec $WEB bin/rails runner 'print Generated::MoveFiles::RemovedFile.new(tenant: %q(op-works), name: %q(console)).content'" > "$M/reverse/removed_console.tf"
   head -3 "$M/reverse/"*.tf   # each starts with the generated header
   ```
7. **Commit, push and open a pull request,** for example "Move console into tenant op-works, by hand (CONSOLE-MOVE-RUNBOOK)", and wait for Infra CI and Console CI. It's reviewed and merged by hand, not through the console's approval, since the console can't apply it. **Don't merge it yet.**

Stopping point **A**.

## Move (the console down)

### 6. Stop the worker

Runs are paused since step 5. Check **Activity → Runs** shows nothing running: a run that started before the pause must finish first, since stopping the worker would cut it off. Then, on the console VM (`ssh "$C"`), note the worker container's name for step 10, and stop it:

```sh
docker ps --filter label=role=worker --format '{{.Names}}'
docker stop $(docker ps -qf label=role=worker)
```

**Check:** `docker ps --filter label=role=worker` lists nothing. A container you stopped stays stopped through the guest's restart and a Docker restart (step 9; Kamal's `unless-stopped` policy) until you start it in step 10.

Make no change from the console's pages from here to step 13, an agent-version change included: they would queue behind the pause and run against roots the console's records don't match yet. The one exception is a missing outbound rule found in step 11.1, added on `op-works`'s **Access** tab once the worker is back.

The web role keeps answering until the target's apply.

### 7. Merge, then save and read the three plans

If a root you plan by hand has an `access_control_*.tf` (Cloudflare Access, ADR 0025), its allow lists are never in git: just before planning it, copy them from the console's **Access Control** tab into the ignored `tf-config/terraform.tfvars` as `access_allow_lists`, with `access_otp_idp_id`, as the README says. Its Access resources must then plan "No changes."; anything else means a list differs from the console's, so stop. Take the addresses out of `terraform.tfvars` afterwards.

1. Merge the pull request from step 5.
2. Save each root's plan from main, before applying any:
   ```sh
   git switch main && git pull --ff-only
   for r in tenants/op-works platform network; do tf-config/bin/tf "$r" init -input=false; done   # the merge added module.console to tenants/op-works
   tf-config/bin/tf tenants/op-works plan -out="$M/target.tfplan"
   tf-config/bin/tf platform plan -out="$M/source.tfplan"
   tf-config/bin/tf network plan -out="$M/network.tfplan"
   ```

   Stopping point **B**.
3. **Read each plan.** `terraform -chdir=<root> show <plan>` gives it in words. With the helpers from "Before you start":
   ```sh
   touched tf-config/tenants/op-works "$M/target.tfplan";  changed tf-config/tenants/op-works "$M/target.tfplan";  disks tf-config/tenants/op-works "$M/target.tfplan"
   touched tf-config/projects/platform "$M/source.tfplan"; disks tf-config/projects/platform "$M/source.tfplan"
   touched tf-config/projects/network "$M/network.tfplan"
   ```
   Never post `show -json`'s output or a saved plan anywhere: they hold the credentials.

   | Root | Must show, and nothing else | Its summary |
   |---|---|---|
   | Target, `tenants/op-works` | `update (import /ha-datacenter/vm/console) module.console.vsphere_virtual_machine.this`, whose `changed` line has `k` `["network_interface"]`: in words, only `network_interface[0].network_id`, from Protected Network's to `t_op_works`'s. `update (import <RECORD_ID>) module.console.cloudflare_record.this[0]`, whose `k` is `["allow_overwrite","content"]`: `content` the console's current address, never a `172.x` Docker bridge (`modules/vm` skips those, #287), and `allow_overwrite`, which the import doesn't read back (VM-ONE-SHAPE's spike step 7, #239). `create module.console.terraform_data.rebuild`, its rebuild record. Under "Changes to Outputs", `console-ipv4` is added: expected. | 2 to import, 1 to add, 2 to change, 0 to destroy |
   | Source, `platform` | `forget module.console.vsphere_virtual_machine.this` and `forget module.console.cloudflare_record.this[0]`. Perhaps rebuild records: the console's forgotten, lb's created. Nothing else of lb or the spike. Under "Changes to Outputs", `console-ipv4` is removed: expected. | 0 or 1 to add, 0 to change, 0 to destroy, 2 or 3 to forget |
   | Network | Nothing: the console has no access file, and `op-works`'s rules were applied in steps 1 and 3. `touched` prints nothing. | "No changes." |

   **Any other change means stop:** another create, a destroy or a replace of the VM or its record, another address, an interface, an alias, Kea, or anything in the network project. Don't apply; roll back from stopping point **B**. If the target's plan stops with an error about the disk, delete step 4's snapshot (**Actions → Snapshots**) and plan again. **Any `disk` change means stop,** whatever else the plan shows: both `disks` lines must print `0`. `disks` is stricter than the console's own disk check (`disk_refusals`): it counts any difference in `disk` at all, so a `0` here passes that check too.

### 8. Apply, in order

Apply each saved plan as it was read. `tf-config/bin/tf` adds variable files, which an apply of a saved plan doesn't take, so apply with `terraform` itself, as the worker does.

**If an apply is cut off** (the laptop slept, the VPN or the terminal dropped), before anything else:

1. Look for `errored.tfstate` in the root's directory (`tf-config/tenants/op-works/` or `tf-config/projects/platform/`): with `-chdir`, Terraform writes it there, not where you ran it. It does when it can't save state to the bucket. If it's there, push it, then move it out of the way:
   ```sh
   R=tf-config/tenants/op-works   # or tf-config/projects/platform
   ls -l "$R/errored.tfstate" && terraform -chdir="$R" state push errored.tfstate && mv "$R/errored.tfstate" "$M/"
   ```
2. If a later command says the state is locked, check the lock is stale: no `terraform` of yours still running (`pgrep -fl terraform`), and the lock's "Created" time is the cut-off apply's. Only then:
   ```sh
   terraform -chdir=<root> force-unlock <lock ID from the message>
   ```
3. `terraform -chdir=<root> state list | grep '^module.console\.'` and the host client's Network adapter 1 tell you where you are: for the target, C (card on Protected Network) or D (card on `t_op_works`); for the source, D (it still lists `module.console`) or E (it doesn't).

1. **The target.** It imports the VM and its record, and moves its card to `t_op_works` in place:
   ```sh
   terraform -chdir=tf-config/tenants/op-works apply -lock-timeout=5m "$M/target.tfplan"
   ```
   **Check:** `terraform -chdir=tf-config/tenants/op-works state list` lists `module.console.vsphere_virtual_machine.this`, `module.console.cloudflare_record.this[0]` and `module.console.terraform_data.rebuild`, and the host client shows `console`'s Network adapter 1 on `t_op_works`. The console is now cut off: its guest still holds its old address, on the new VLAN.

   **It ends with an error, and that one is expected:** "guest tools report no address that can be its own", on `module.console.cloudflare_record.this[0]`. The card has just moved, so the guest has no address in `op-works` yet. The VM is imported and moved all the same. Go on: step 9.4 sets the record. The record may be missing from the list above until then.

   **If it fails with anything else:** stopping point **C** if the host client still shows the card on Protected Network, else **D**. Fix the cause and plan and apply the target again (it plans what's left of the import, plus the card), or roll back.

   Stopping point **D**.
2. **The source.** It only forgets `module.console`; nothing is destroyed:
   ```sh
   terraform -chdir=tf-config/projects/platform apply -lock-timeout=5m "$M/source.tfplan"
   ```
   **Check:** `terraform -chdir=tf-config/projects/platform state list | grep '^module.console\.'` prints nothing, and the host client still lists `console`, powered on. **If it fails:** the VM is in both states, its card on `t_op_works`. Plan the source again, read it as in step 7 (forget only), and apply it.

   Stopping point **E**.
3. **The network project.** Its plan was "No changes.": there's nothing to apply. **Check:** `tf-config/bin/tf network plan` still ends "No changes."

### 9. Restart, its address, Docker, its DNS record

1. **Restart.** In the host client, open `console` and choose **Actions → Guest OS → Restart**. Use **Power → Reset** only if guest tools don't answer.
2. **Its address.** Wait for an IP address from `10.27.192.18` to `10.27.192.30`, `op-works`'s DHCP range. The console runs Docker, so the summary may show a Docker bridge's address (`172.16.0.0/12`, such as `172.18.0.1`) first: look at the VM's full address list (**Networking**), not only the first. OPNsense's Kea leases (**Services → Kea DHCP → Leases DHCPv4**) list it too. No address after a few minutes means one of these:
   - the guest has a static address: fix it in the VM's console window;
   - the uplink doesn't carry `op-works`'s VLAN: switch2's trunk to the ESXi host;
   - Kea doesn't serve `t_op_works`: its subnet should be under **Services → Kea DHCP → Kea DHCPv4**, made by the network project.
3. **Docker, by hand.** MOVE-RESTARTS-SERVICES (#275) restarts Docker after a move the worker runs, but not on the console's own VM: restarting its Docker would stop the worker doing it, so its Services tab offers no **Restart services**. Docker fixes each container's upstream resolvers when it starts, and the console VM's Docker may have started before its DHCP lease, as stg-shadetree's did (2026-12-15). From a host on the legacy protected /24, or in the VM's console window:
   ```sh
   ssh -J "$J" engineer@<new address>
   grep nameserver /etc/resolv.conf     # must be 10.27.192.17, op-works's gateway
   for c in $(docker ps -q); do printf '%s: ' "$(docker inspect -f '{{.Name}}' "$c")"; sudo grep -hE '^nameserver|ExtServers' "$(docker inspect -f '{{.ResolvConfPath}}' "$c")" | tr '\n' ' '; echo; done
   ```
   Each container must list the gateway: `nameserver 10.27.192.17`, or `nameserver 127.0.0.11` with `# ExtServers: [host(10.27.192.17)]` on the kamal network. If the host's `resolv.conf` has no gateway, renew its lease first (`sudo ifdown <nic> && sudo ifup <nic>` in the VM's console window, or restart again). If any container lists `127.0.0.1`, `::1` or nothing, restart Docker itself:
   ```sh
   sudo systemctl restart docker
   systemctl is-active docker && docker info --format '{{.ServerVersion}}'   # "active", then a version
   docker ps --format '{{.Names}}\t{{.Status}}'
   ```
   `postgres`, the web container and `kamal-proxy` must be `Up`; the worker stays stopped. The preseed accessory (if `IMAGE_BUILD_HTTP` is set) may be stopped or restarting: it binds the old `IMAGE_BUILD_HTTP` address, which the VM no longer has, until step 12's Deploy starts it on the new one. Leave it. Start any other that isn't, in this order: `docker start postgres`, then the web container, then `docker start kamal-proxy`. Run the resolver loop again. Then check the web role answers locally:
   ```sh
   curl -sk -o /dev/null -w '%{http_code}\n' --resolve <APP_HOST>:443:127.0.0.1 https://<APP_HOST>/up   # 200
   ```
4. **Its record,** with a plan targeted at it, from your laptop:
   ```sh
   tf-config/bin/tf tenants/op-works plan -target=module.console.cloudflare_record.this -out="$M/dns.tfplan"
   touched tf-config/tenants/op-works "$M/dns.tfplan"; changed tf-config/tenants/op-works "$M/dns.tfplan"
   terraform -chdir=tf-config/tenants/op-works apply -lock-timeout=5m "$M/dns.tfplan"
   ```
   The plan must change only `module.console.cloudflare_record.this[0]`, `k` `["allow_overwrite","content"]`, since step 8's apply stopped before it (it may say `import` too). `content` goes from the old address to the new one, in `10.27.192.18` to `10.27.192.30`. Anything else means stop: don't apply it. "guest tools report no address that can be its own" means VMware Tools reports only Docker bridges so far: wait a minute and plan again.
5. **Make OPNsense answer with the new address,** for lb and the tenants. The old one may be kept for up to an hour, by OPNsense or by a resolver it asks, and the tunnel is down as long as lb gets it. So say it by hand for that hour: **Services → Unbound DNS → Overrides**, **Host Overrides**, add:
   - Host `console-vm`, Domain `hostilecity.net`, Type `A`, IP address: the new one, Description `console move, remove after an hour`.

   **Save**, then **Apply**.
6. **Check the name** on lb. It must give the new address:
   ```sh
   ssh "$J" 'getent hosts console-vm.hostilecity.net'
   ```
   If it doesn't, restart Unbound in **Services → Unbound DNS → General**, and look again.
7. **The tunnel.** Open the console's URL. If the tunnel can't reach it, restart cloudflared on lb (`sudo systemctl restart cloudflared`, or its container), since it may still hold the old address. lb reaches the console's 443 through the protected /24's allow-all rule.
8. **An hour or more after 4's record change, remove the override** and **Apply**. Don't leave it: it would hide any later address. Then flush what's left, on OPNsense's shell, and check on lb again as in 6:
   ```sh
   unbound-control -c /var/unbound/unbound.conf flush console-vm.hostilecity.net
   ```
   If the old address comes back, put the override back for another hour. The rest of the runbook doesn't wait for this.

### 10. Tell the console's database, then start the worker

If step 5's pause is more than 3 hours old, pause again first (step 5's command, at the new address): the task below refuses once it has lifted.

The worker is still stopped, so no plan has seen the move. Move the records first, so the next plans find the console where it is. On the console VM, at its new address (step 9.3's `ssh -J`):

1. Move its records, naming yourself for the audit log and the move's merge commit (from step 7):
   ```sh
   docker exec -e ACTOR=<your operator email> -e MERGE_SHA=<the merge commit> $(docker ps -qf label=role=web | head -1) bin/rails 'tenants:move_records[console,op-works]'
   ```
   It must run before the worker starts: a plan of `legacy/platform` that no longer finds `console` would mark its row removed and clear its fleet-cmdb columns. It refuses unless runs are paused. In one transaction, as a move's step 5 does, it moves the console's instance row (its protection, exposed ports and fleet-cmdb columns with it; the console's own are empty, its agent enrolled by hand), its services and backup policy, and its backup, service and size history and PostgreSQL reads to `op-works`. It records "Move by hand recorded" in the audit log, and proposes the tidy change. Until `console_vm` names `op-works` (step 12), that audit entry is what makes the console still refuse a move of its own instance. Runs and changes keep the tenant they ran in, and backups in the bucket are keyed by the VM's name, so nothing moves there. It prints:
   ```
   console's instance, services, backup policy and history, service checks, sizes and PostgreSQL reads are tenant op-works's.
   Change #N deletes import_console.tf and removed_console.tf: its plans run once the worker is back.
   ```
2. Start the worker, then lift the pause. The second prints `true`:
   ```sh
   docker start <the container from step 6>
   docker exec $(docker ps -qf label=role=web | head -1) bin/rails runner 'p DeployPause.resume!'
   ```
   **Check:** `docker ps --filter label=role=worker` lists it `Up`, and its resolvers are the gateway's (step 9.3's loop).

## Check (the console back)

### 11. The worker's reach, and the integrations

1. **Outbound,** on the console VM: [the outbound test](#the-outbound-test)'s commands again. Every line `ok`. A `FAIL` is a missing outbound rule or alias: add it on `op-works`'s **Access** tab (step 1) and approve its change. That needs the worker to reach GitHub, OPNsense and the state bucket.

   **If it can't reach those,** make a rule by hand for now, or roll back from stopping point **E**. In OPNsense, **Firewall → Automation → Filter**, not `t_op_works`'s own tab: the tenant's last rule blocks the rest before that tab is ever read. **Add:** Sequence `6000`, Action **Pass**, Quick on, Interface `opt9` (`t_op_works`), Direction **in**, Version IPv4, Protocol TCP, Source `10.27.192.16/28`, Destination the host's address or alias, its port, Description `console move, by hand`. **Save**, then **Apply**. Any sequence below 9000 is read before the block.

   **To remove it:** add the same rule on the **Access** tab and apply it, then delete the one by hand in **Firewall → Automation → Filter** and **Apply**, and run the test again. The console never touches a rule it didn't make.
2. **Sign in** to the console again, in a private window: it proves the web role reaches Google.
3. In **Settings → Integrations**, open each and press **Test the saved settings**. Each must pass from the new address:
   - **ESXi host** and **ESXi host networking**
   - **OPNsense**
   - **GitHub**
   - **State bucket**
   - **Backup bucket**, if set up
   - **Cloudflare**
   - **fleet-cmdb**: its operator API, by its private name
   - **Instance access (SSH)**
4. Press **Refresh** on **Instances**. `op-works`'s plan and `legacy/platform`'s must both end "No changes." That shows the worker cloned from GitHub, read both states from the bucket, and refreshed ESXi and Cloudflare. `console` is listed in `op-works` with its new address.
5. On an instance's **Services** tab, press **Check now**: on one in another tenant (shadetree, through `tenant_management`), and on lb, still on the legacy protected /24. The worker reaches both over SSH.
6. **Alert mail.** The worker alone holds the SMTP password. Check `ALERT_EMAIL` is set on the worker (`docker exec $(docker ps -qf label=role=worker | head -1) printenv ALERT_EMAIL` prints your address), then send a test, and check it arrives:
   ```sh
   docker exec $(docker ps -qf label=role=worker | head -1) bin/rails runner 'p Alerts.deliver(subject: "Test after the console moved", body: "SMTP works from tenant op-works.")'
   ```
   It prints `true` once the mail is sent.
7. **The tidy change** (step 13) has its two plans and its pull request: a push to GitHub from the new address.

**If any check fails** and adding the outbound rule it lacks (step 1) doesn't fix it within the window, roll back from stopping point **E**.

### 12. Update what still holds the old address

The console can't change these (`MoveRequest::HOLDERS`):

- The GitHub `console` environment's variables:
  - `DEPLOY_HOST` and `DEPLOY_KNOWN_HOSTS`, if they name the address rather than `console-vm.hostilecity.net`;
  - `IMAGE_BUILD_HTTP`: the new address, the same port. It must be an IP address, so give the console a Kea reservation in `10.27.192.16/28` (**Services → Kea DHCP → Kea DHCPv4**, Reservations, its MAC from the host client) to keep it. The preseed accessory still listens on the old address until the Deploy below starts it on the new one;
  - `DB_HOST`, if it names the address;
  - `TRUSTED_PROXIES` needs nothing: it names lb, not the console.
- The tunnel's origin (`ORIGIN_HOST`), if it names the address rather than a name.
- `known_hosts` on any machine that reaches the console by address.
- **Deploy,** which step 5 turned off: `gh workflow enable deploy.yml`, once the variables above are right and before the next line's merge.
- **`console_vm` in `console/config/console.yml`:** `{ tenant: op-works, name: console }`. Until this is deployed, the console knows its own instance only by the "Move by hand recorded" audit entry (`MoveRequest.console_vm?`). Open a pull request with this line and merge it once Console CI passes, **before you approve the tidy change**. Its Deploy goes to the new `DEPLOY_HOST`: the console VM pulls the image from GHCR and its layers from `pkg-containers.githubusercontent.com` (step 1's `GHCR` and `GitHub_content` rules), and the Deploy starts the preseed accessory on the new `IMAGE_BUILD_HTTP`.

Once that Deploy has finished:

- **An image build.** Press **Build now** on **Images**. Its run downloads the ISO (`cdimage.debian.org`), reaches the build VM over SSH on the protected /24, serves the preseed, and its test boot must pass.
- **fleet-cmdb:** **Test the saved settings** on its integration again. The console's agent was enrolled by hand, so the console holds no fleet-cmdb host for it (owner, 2026-12-17: console, fleet and security keep their hand-enrolled agents): its Services tab's Fleet agent card says "Not pre-registered by the console" before and after the move, and nothing about the agent moves with the records. Check the host in fleet-cmdb's own dashboard instead: it shows the new address after the agent's next report.

Delete the step 4 snapshot once everything has run normally for a day, and then `$M` on your laptop (`rm -rf "$M"`): it holds the states, saved plans and the database dump, all with secrets in them.

### 13. The tidy change

`tenants:move_records` proposed it, as the console does after a move: it deletes `tf-config/tenants/op-works/import_console.tf` and `tf-config/projects/platform/removed_console.tf`. Until it's applied, no instance named `console` is requested or moved into either root, and `console` isn't resized.

Approve it on its page once step 12's Deploy has finished and both plans show "No changes." It needs no second factor (owner, 2026-12-13), and its apply changes nothing. Anything in either plan means the move isn't finished: find out why first.

If it was closed without being applied, propose it again (once `console_vm` names `op-works`, the task finds `legacy/platform` from the audit log):

```sh
docker exec $(docker ps -qf label=role=web | head -1) bin/rails runner 'p ConsoleMove.new(name: "console", target: "op-works").propose_tidy!(actor: ConsoleMove.actor(ENV["ACTOR"])).id'
```

Then move the console's notes from `tf-config/projects/platform/README.md` to `op-works`'s tenant page. `legacy/platform` still holds lb, so it stays until [break-out-lb.md](break-out-lb.md), which comes next.

## What's manual today

The console runs none of these for its own instance, and some for no instance yet:

- **Every Terraform step** (7 to 9, and rollback), from your laptop: the console can't apply a move that cuts off its own worker.
- **Restarting Docker after the move** (step 9.3): MOVE-RESTARTS-SERVICES (#275) restarts the Docker daemon and containers, and checks their resolvers, after a move the worker runs and from a VM's Services tab, but never on the console's own VM, whose Docker runs the worker.
- **The aliases** (step 1): the console never creates or edits OPNsense aliases (ADR 0016). You make them, then **Sync now**.
- **`tenant_management`** (step 3): a hand-written file, applied from your laptop.
- **Pausing runs, and stopping and starting the worker** (steps 5, 6, 10).
- **Unbound's override, for an hour, and restarting cloudflared** (step 9).
- **What holds the old address** (step 12): the GitHub variables, the Kea reservation for `IMAGE_BUILD_HTTP`, `known_hosts`, and the `console_vm` pull request.

## Rollback

From your laptop, at the stopping point you reached. Afterwards, start the worker and lift the pause (step 10.2) if they're stopped, turn Deploy on again (`gh workflow enable deploy.yml`), and run step 11's checks.

**A. The pull request is open.** Close it, and lift the pause:

```sh
ssh "$C" "docker exec $WEB bin/rails runner 'p DeployPause.resume!'"
```

`op-works`'s outbound rules and `tenant_management`'s entry can stay: they serve nobody until an instance is in `op-works`.

**B. Merged, and the target's state holds nothing of `console`.** That includes a target apply that failed before importing anything: `terraform -chdir=tf-config/tenants/op-works state list | grep '^module.console\.'` prints nothing.

1. Revert the merge on GitHub (**Revert** on the pull request), and merge the revert once Infra CI passes. Every file is back as it was.
2. On main, plan all three roots with `tf-config/bin/tf`. Each must show "No changes."

**C. The target's apply failed part way, the card still on Protected Network** (the host client shows Network adapter 1 on Protected Network). The target's state may hold the import, which `legacy/platform`'s state also holds. This is the console's Abandon (owner, 2026-12-13), by hand, since the console can't run it on itself: `terraform state rm` of exactly the import addresses the target's state holds and the rebuild record, and nothing else.

1. List what it holds:
   ```sh
   terraform -chdir=tf-config/tenants/op-works state list | grep '^module.console\.'
   ```
2. Remove the two import addresses and the rebuild record, those it lists, and only those. `grep -Fx` keeps the exact addresses `state list` printed, and the loop works on macOS's shell and on Linux:
   ```sh
   T=tf-config/tenants/op-works
   terraform -chdir=$T state list | grep -Fx -e 'module.console.vsphere_virtual_machine.this' -e 'module.console.cloudflare_record.this[0]' -e 'module.console.terraform_data.rebuild' |
     while IFS= read -r a; do terraform -chdir=$T state rm -lock-timeout=5m "$a"; done
   ```
   `state list` then prints nothing under `module.console`. Nothing in vSphere or Cloudflare changes: `state rm` only forgets.
3. Then B.

**D. The target's apply finished, the source's not.** The VM is in both states, its card on `t_op_works`. Going on with step 8.2 is usually simpler. To go back:

1. Put the card back. In the host client, `console` → **Edit settings** → **Network adapter 1** → **Protected Network** → **Save**. Then **Actions → Guest OS → Restart**, and check it has its old address again (Kea's reservation), and `dig +short console-vm.hostilecity.net` gives it: the record hasn't changed yet. Check its containers' resolvers as in step 9.3, and restart Docker if they need it.
2. Then C, steps 1 to 3.

**E. The source forgot it** (step 8.2 ran). The VM is in `op-works`'s state alone, so neither a revert nor `state rm` takes it back. Going on is the way, and step 11's failures should be fixed toward it. To go back anyway, reverse the move by hand with a second pull request. Do the records first, while the VM still answers at its new address, then the card:

1. **If step 10 ran,** on the console VM at its **new** address, through the jump host (not `ssh "$C"`: once step 9 ran, `console-vm.hostilecity.net` resolves to the new address, and before it the VM may not answer there at all; give the address explicitly):
   ```sh
   N=<the console's new address, 10.27.192.18 to .30>
   ssh -J "$J" "engineer@$N" "docker exec $WEB bin/rails runner 'r = DeployPause.pause!(revision: %q(console-move-back)); puts r.paused ? %q(Paused.) : %q(Busy: runs ) + r.busy.map(&:id).join(%q(, ))'"
   ```
   Wait for **Activity → Runs** to show nothing running (pause again if it said "Busy"), then stop the worker and note its name, as in step 6:
   ```sh
   ssh -J "$J" "engineer@$N" "docker ps --filter label=role=worker --format '{{.Names}}'; docker stop \$(docker ps -qf label=role=worker)"
   ```
   Reject the tidy change on its page. If it was applied already (step 13), there's nothing to reject, and the steps below stay the same: the two files it deleted are simply gone when step 4 reverts the merge. Then move the records back:
   ```sh
   ssh -J "$J" "engineer@$N" "docker exec -e ACTOR=<your operator email> $WEB bin/rails 'tenants:move_records_back[console,op-works]'"
   ```
   It moves the instance row, services, backup policy and history, service checks, sizes and PostgreSQL reads back to `legacy/platform`, and audits it as "Move by hand recorded", from `op-works` to `legacy/platform`. If step 10 didn't run, the worker is still stopped and runs still paused from steps 5 and 6.
2. **If step 12 ran,** put back what it changed, before the card moves:
   - open a pull request reverting the `console_vm` change (`{ tenant: legacy/platform, name: console }`), and merge it only at step 7 below: a merge to main deploys, and a Deploy now would start the worker;
   - set the GitHub `console` environment's `DEPLOY_HOST`, `DEPLOY_KNOWN_HOSTS` and `IMAGE_BUILD_HTTP` (and `DB_HOST`, `ORIGIN_HOST`) back to their old values;
   - delete the console's Kea reservation in `10.27.192.16/28` (**Services → Kea DHCP → Kea DHCPv4**, Reservations). Keep the one on the protected /24.
3. **The card.** Put it back and restart, as in D.1: the guest takes its old address from its Kea reservation on the protected /24, and `ssh "$C"` works again once the record is fixed below. Check its containers' resolvers as in step 9.3. If step 9 ran, the record still gives the new address: the plans below fix it.
4. On a new branch from main, revert the move's merge commit (`git revert -m 1 <merge sha>`), then add the reverse move's files from step 5.6:
   ```sh
   cp "$M/reverse/import_console.tf" tf-config/projects/platform/
   cp "$M/reverse/removed_console.tf" tf-config/tenants/op-works/
   ```
   Open the pull request, and merge it once Infra CI passes. Runs stay paused and the worker stopped (step 1, or steps 5 and 6).
5. Pull main and init the three roots, as in step 7.2. Save and read the three plans as in step 7, the other way round: `legacy/platform` imports both (its card already on Protected Network, so only the record's `content` and `allow_overwrite` change), `op-works` forgets both, the network project shows "No changes." No `disk` change. Apply them in that order, as in step 8.
6. Plan `legacy/platform`'s record alone, as in step 9.4 with `platform` in place of `tenants/op-works`, and `tf-config/projects/platform` in place of `tf-config/tenants/op-works`: it must show "No changes." now. Point the override at the old address (or remove it, an hour after this apply) and check on lb, as in step 9.5 to 9.8.
7. A third pull request deletes `tf-config/projects/platform/import_console.tf` and `tf-config/tenants/op-works/removed_console.tf`. Both plans must show "No changes." Then start the worker and lift the pause (step 10.2, at the old address). If step 2 opened the `console_vm` revert, merge it now and let its Deploy run.

**If the VM itself is broken,** go back to the step 4 snapshot in the host client. That leaves the instance **off**, with its card on **Protected Network** again, and its database as it was then: anything written since is lost. Then:

1. Turn it on. It has its old address, and **its worker starts with it, with runs not paused**: stop the worker at once (step 6's `docker stop`), and pause runs (step 5).
2. Do whichever of B to E you reached, so Terraform's states and the DNS record match it again. The card is back already, so skip putting it back.

## Dry run

**None is on record.** #242 asked for this runbook's Terraform steps (7 to 9, and C's `state rm`) to be run first on a throwaway VM, with the log attached to it, and it was closed without one. Whether to skip it is the owner's choice.

What there is instead: the console ran the same files and applies, in the same order, for stg-shadetree and shadetree (2026-12-15 and 16), and for fleet and security out of legacy tenants (2026-12-22), the last two with the rebuild record. Never tried on any instance: the steps by hand from a laptop, an instance with a snapshot, and each rollback.

To do one: TENANT-MOVE's kit in `tf-config/test-moves/` ([its runbook](tenant-move-spike.md)), a snapshot of the stand-in first, and the log on #356.

## Notes: gaps this runbook works around

Not decided here; listed so they're seen:

- **The legacy protected /24's allow-all rule** is what lets lb, the runner and build VMs reach the console after the move. If it's removed, the console needs exposed ports (HTTPS 443, the preseed port, SSH) and inbound rules into `op-works` from wherever lb, the runner and build VMs are then. It also means any VM on that /24 reaches every tenant today, whatever the tenants' rules.
- **lb leaving the protected /24 before the console** (ADR 0024 section 5's public tenant for lb) isn't covered: the inbound rule its tunnel would need can only target the console once the console is in `op-works`.
- **`DockerRead` rows** (the Docker tab's reads) aren't moved either: the console's Docker tab is empty until its next hourly read, or a Refresh.
- **`RunnerRead` rows** (the GitHub runner tab's reads) are keyed by tenant and aren't moved by a move's step 5 or by `tenants:move_records`. The console VM runs no GitHub runner, so nothing is lost here.
