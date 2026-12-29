# INSTANCE-RENAME: rename an instance and its DNS name

Implementation details for the GitHub issue with this key. Requirements: FR-2.2, FR-2.3, FR-S.2, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21), [SETTINGS-TAB](settings-tab.md) and [CHANGE-PAGE](change-page.md). The inventory below is of main at `359690f`.

## Owner decisions (owner, 2026-12-22)

"I'd like the ability to rename an instance and update its DNS record as well."

1. **DNS name:** it follows the new name, but can be edited. The form suggests `<new name>-vm`, or since HOSTNAME-FIELD the new name alone when it has no `-vm` now.
2. **Old DNS name:** removed right away. Nothing keeps it working.
3. **Hostname:** the rename also changes the server's own hostname. The name is the same in the console, vSphere, DNS and on the server.

The owner approved the mockups on 2026-12-22, with the suggested answer to each question below: see [Answered](#answered). The spikes come before the build.

## Mockups

In `docs/mockups/console/`: `settings-rename.html` (the Name card), `settings-rename-dialog.html` (Rename, open), `settings-rename-dialogs.html` (its variants and refusals), `settings-rename-states.html` (every state of the card), `change-rename-waiting.html`, `change-rename-done.html`, `change-rename-failed.html`.

## What depends on the name

Paths under `console/` leave out `console/app/`. **Changes**: the rename changes it. **Kept**: it keeps the old name on purpose. **Decide**: see the question.

### Terraform, vSphere and DNS

| What | Where | With a rename |
|---|---|---|
| Instance file `instance_<name>.tf`, module `<name>`, `<name>_cloud_init`, output `<name>-ipv4` | `services/generated/instance_file.rb`, `writer.rb` | **Changes.** New file, old one deleted, in one commit. The new file has `moved { from = module.<old>, to = module.<new> }`: same root, one state, so no import. The cloud-init module holds no resources |
| vSphere name | `tf-config/modules/vm/main.tf`, `name = var.name` | **Changes, in place.** In hashicorp/vsphere 2.12.0 `name` isn't ForceNew and asks for no restart (`virtual_machine_config_structure.go`). Spike 1 |
| DNS record | `modules/vm/main.tf`, `cloudflare_record.this` | **Changes, by replacement.** In cloudflare 4.52.8 `name` is ForceNew (`schema_cloudflare_record.go`): the old record is deleted, then the new one created. See "Never `create_before_destroy`" below |
| `dns_name` in the file | `instance_file.rb`; `ansible/inventory.py` | **Changes.** Left out when it is `<new>-vm`. The zone doesn't change |
| Volumes: `vsphere_virtual_disk.<origin>_<volume>`, `volumes/<origin>/<volume>.vmdk` | `InstanceFile.volume_resource`, `VOLUME_PATH`; ADR 0017 | **Kept.** The path names the instance the volume was added to, as after an Attach. Changing `vmdk_path` would change the disk itself |
| Mounts `/srv/<volume>`, labels `opw-<volume>` | `ansible/roles/volumes` | Not named after the instance |
| The VM's own folder on the datastore | ESXi | **Kept.** ESXi renames the VM, not its files. A later rebuild makes a folder with the new name |
| Static MAC address, DHCP lease, Kea reservations made by hand | `mac_addresses`; `modules/tenant/main.tf` (Kea subnets only, no reservations) | Address **kept**: leases go by the card, not the name. `mac_addresses.instance_name` changes. A reservation's own hostname text is the owner's |
| guestinfo metadata (`instance-id`, `local-hostname`) | `modules/cloud-init/templates/`; `ignore_changes = [extra_config]` | **Kept, and must be.** A new `instance-id` makes cloud-init treat the server as new. A later rebuild writes the new name |
| Volumes file of a retired instance, `volumes_<name>.tf` | `services/generated/volumes_file.rb` | None while it runs. A later retire writes it under the new name, with the old paths |

### Access, tunnel and Cloudflare Access

| What | Where | With a rename |
|---|---|---|
| Its tenant's rules: `vms` key, host, host and port aliases, targets | `services/generated/tenant_access_file.rb`; `modules/tenant_access` | **Changes, in place.** Filters are keyed by the target's id. Host and port aliases are keyed by the name, so the file needs `moved` blocks for them (`state["moved"]` exists). OPNsense updates what uses an alias when it is renamed (`AliasController::setItemAction`), and browningluke/opnsense 0.26.0 doesn't replace on `name`. Spike 3 |
| Rules in any tenant with it as the source (`source`, `source_host`, legacy networks only) | the same, in every `access_tenant_*.tf` | **Changes, in place** |
| Notes on rules | the same | **Kept**: the owner's text |
| An access file of its own, `access_<name>.tf` | `services/generated/access_file.rb`; `modules/access` | Refused: its rules move into its tenant's file first. No such file is on main |
| Exposed ports | `port_exposures.instance_id` | Follow the instance's row |
| Tunnel routes to it, in any instance's services file (`vm: <name>`) | `ansible/inventory.py` (`origins`); `roles/cloudflare_tunnel/templates/config.yml.j2` | **Changes**, in every tenant. A route left behind would point at `<old>-vm`, which no longer exists |
| A tunnel installed on it: `instance_<name>.tunnel.tf`, `module.tunnel_<name>`, its credential output | `services/generated/tunnel_file.rb` | File, module and output **change**, with a `moved` block. The tunnel's own name in Cloudflare is a separate input and is **kept**: `name` is ForceNew, so changing it would make a new tunnel |
| Public hostnames, their records | `modules/cloudflare_tunnel` | **Kept** |
| Cloudflare Access: `access_control_<name>.tf`, `module.access_control_<name>` | `services/generated/access_control_file.rb` | File and module **change**, with a `moved` block. Applications are named by hostname, so nothing changes in Cloudflare |

### The server and its services

| What | Where | With a rename |
|---|---|---|
| Hostname, `/etc/hosts` | `modules/cloud-init/templates/` (`preserve_hostname: false`, `manage_etc_hosts: true`) | **Changes**, by a new play. On each boot cloud-init leaves a hostname someone changed (`Distro.update_hostname`) but writes `/etc/hosts` again with the old name. User data wins over `/etc/cloud/cloud.cfg.d`, so a file there can't turn that off; one that sets `cloud_init_modules` without `update_hostname` and `update_etc_hosts` should. Spike 2 |
| Services file `instance_<name>.services.yml` | `services/generated/services_file.rb` | File **changes**, contents don't, but for tunnel routes and the backup folder |
| Inventory host name `<dns name>.<zone>` | `ansible/inventory.py` | **Changes.** It reads `dns_name` and, since 2026-12-23, the file's own `dns_zone` |
| SSH host key in the worker's `known_hosts` | `jobs/runs/ansible_work.rb` | **Changes.** The pinned key moves to the new name, under the file's lock. It is never trusted afresh |
| Backups in the bucket: `pgdump/<period>/<name>/`, `/pgbackrest/<name>` | `roles/backup_agent/templates/`; `jobs/runs/backup_*`, `restore_*` | **Kept (Decide, question 1).** pgBackRest's stanza is `main` everywhere |
| pgBackRest passphrase, an HMAC of the name | `services/integrations/backup_bucket.rb` | **Kept**, with the folder. With the new name the old repository can't be read |
| GitHub runners `<name>-<n>`, their folders and units | `ansible/filter_plugins/github_runner.py`; `roles/github_runner` | **Decide, question 2.** After a rename the role takes the old units for someone else's and refuses |
| Service secrets | `service_secrets.name` | **Kept**: named by the owner, not the instance |
| Containers and running programs | | Keep running. One that read the hostname at its start shows the old one until it restarts |
| fleet-cmdb host | `services/integrations/fleet_cmdb.rb`; fleet-cmdb's `operator_api/v1/hosts_controller.rb`, `hosts_controller.rb` | Same host, same id, no new enrollment. **Its name can't be changed from here ([answer 3](#answered)):** the operator API pre-registers, reads, re-enrolls and retires, and only the dashboard edits. A later retire must send the hostname fleet-cmdb has, read by id, not the instance's |

### The console

| What | Where | With a rename |
|---|---|---|
| The instance's row: name, address `module.<name>`, DNS name, file values | `models/instance.rb`; `services/runs/instance_sync.rb` | **Changes.** The same row, so its page, exposures and fleet-cmdb host stay. Until it is changed, instance sync must leave both names alone, or it would mark one removed and make the other new |
| Services, checks, sizes, reads, by tenant and name | `Instance::MOVED_RECORDS`, plus `RunnerRead`, `TunnelRead` | **Changes** |
| `volumes.instance_name` | `models/volume.rb` | **Changes** |
| Open alerts, by key | `services/alerts.rb`, `jobs/alerts/check_job.rb` | **Changes**, so none resolves and comes back |
| Past changes, runs and audit entries | `change_requests.target_path`, `runs.parameters`, `audit_events` | **Kept.** History is never rewritten. The rename is an audit entry with both names, and Activity finds what came before it under the old one |
| "What main's file says", by path | `ChangeRequest.last_merged`, `InstanceSettings#latest` | The rename is the first change of the new path |

### Outside the console

It can't see or change these. The dialog and the done page say so: deploy settings in app repositories (Kamal hosts, database hosts), GitHub variables, people's SSH settings and `known_hosts`, and anything else that uses the old DNS name. An address, unlike a name, doesn't change.

## What refuses a rename

The server checks at the request, again under the request lock, at approval and before the merge.

**In place of the button**

| When | Words |
|---|---|
| A change is open on it, on its tenant's root, on the network rules if they name it, or on a services file that routes to it; or a move holds one of them | Finish the open change first |
| Its backup for a rebuild is running; its move isn't tidied | As the other cards |
| It runs the console (`MoveRequest.console_vm?`) | Runs this console: can't be renamed. The apply would cut off its own worker, and `console_vm` names it |
| It is off | Powered off: start it first. The hostname is changed on the running server |
| It isn't created yet, or its file is written by hand | As the other cards |
| Instance access isn't set up | Set up Instance access first |
| It has the GitHub runner | Remove GitHub runner first ([answer 2](#answered)) |
| It has an access file of its own | Its access rules must join its tenant's first |

**Under a field**

- **Name:** `InstanceFile::NAME` and `RESERVED`; not an instance or an open request in any tenant (`VmRequest.name_holder`, ADR 0023 point 8); no kept volumes under it; no retired instance of its tenant, whose row holds the name; no backup folder another instance writes to.
- **DNS name:** one DNS label of at most 63 characters, so a name over 60 needs an edited one; not another instance's; no record of that name in the zone. The worker asks Cloudflare's API, as `TunnelWork#refuse_existing_records!` does. **The form never looks the new name up in DNS**, as `VmRequest::Dns.taken` does: a "no such name" answer would be remembered, and rules and tunnels could miss the new record for as long.
- **DNS name in use by an integration** ([answer 6](#answered)).
- Nothing changed: Rename stays off.

`VmRequest` gains the backup folder check too: a new instance under the old name would write into the renamed one's backups.

No name is typed. FR-S.3 asks for it on destructive actions; a rename loses no data and can be renamed back. It is approved like every change, with a code at most once in 8 hours ([CODE-DIALOG](code-dialog.md)). Trying again what is left asks for none.

## The order, and what is true if it stops

One change, kind `rename`, one approval of every plan. It takes holds, as a move does, on its tenant's root, the network root when rules name it, and the roots of the tunnels that route to it.

| Step | What it does | If it stops here |
|---|---|---|
| Final checks | Reaches the server at its address with the pinned host key and sudo; waits for CI; merges; plans again and checks the plans | Before the merge: nothing changed. After it: git has the new name, nothing else does |
| Change its name and DNS name | Applies the tenant's root, then, in one transaction, renames the console's records; then moves the host key | vSphere, DNS or neither may be renamed; the old DNS name may be gone with no new one yet. The next plan shows what is left |
| Update access rules | Applies the network root. Skipped when no rule names it | Rules still follow the old DNS name, so they stop matching once OPNsense looks again |
| Point its hostnames at the new name | The tunnel role alone, on each tunnel that routes to it. Skipped when none does | Those public hostnames are down |
| Change its hostname | The new play. The holds are gone by then | Renamed everywhere else; the prompt still says the old name |

The server is reached by its address, with its inventory name as the host key alias, as a rebuild's first contact is, so no step waits for DNS.

**Try again** in the first three steps plans again and asks for a new approval. In the last two nothing is left to plan: the rename is applied, holds nothing, and Try again does only what is left, without an approval. There is no undo: finish it, then rename it back.

The `moved` blocks go with the file's next write. Until then Terraform refuses a new `module.<old>` in that root, so a request for the old name writes the renamed instance's file without them in the same change.

## What is interrupted

- **The instance:** nothing restarts, and its address stays.
- **The old DNS name:** gone at once. Machines that looked it up may remember it for up to 5 minutes (`ttl = 300`, DNS-TTL).
- **Access rules for it:** from the DNS change until OPNsense resolves the new name.
- **Public hostnames routed to it:** from the DNS change until each tunnel has its new configuration.

## It never destroys the instance or a volume

- **What exists:** `TerraformPlan#disk_refusals`, through `refuse_disk_changes!`, refuses any plan that replaces a VM or deletes, replaces or alters a volume or a disk.
- **What it misses:** it allows a VM's plain delete, since a retire is one. And `refuse_protected!` compares the plan's addresses with the console's, so during a rename it looks for `module.<old>` in a plan that says `module.<new>` and finds nothing. The DNS record's replacement also makes `planned_action` read "replace" for the whole instance.
- **So a rename gets its own check,** `Runs::RenameCheck`, like `MoveCheck`, on every plan of the change. In the tenant's root it allows only: the VM moved from `module.<old>` and updated in `name` alone; that record replaced, with only its name different, or untouched; the tunnel's and Cloudflare Access's modules moved with no change; the `<name>-ipv4` and credential outputs renamed. In the network root: moves, and in-place updates of aliases and rules that name the instance. Any other create, delete or replace is refused. A repeated plan may hold less, and may create the record when the old one is already gone.
- **Never `create_before_destroy` on the record.** It would close the short gap without a record, but Terraform passes it on to what the record depends on: the VM. A rebuild would then make the new VM before removing the old one, with the same volumes.

## Spikes, by hand, before the build

[The runbook](../../runbooks/rename-and-volume-delete-spike.md) does these on a throwaway instance with one volume, on the owner's host, in one session with [VOLUME-DELETE-ATTACHED](volume-delete-attached.md)'s hand test. The results go on the issue.

1. **vSphere and Terraform.** Write its file under a new name with the `moved` block. *Plan:* the VM moved and updated in `name` only, the record replaced, the volume untouched, nothing else. Apply. *Then:* uptime hasn't reset, the host client shows the new name, `/srv/<volume>` is still mounted, and a second plan is empty. Rebuild it once and check that the volume comes back.
2. **Hostname.** `hostnamectl set-hostname`, change `/etc/hosts`, add the `cloud.cfg.d` file. Restart **twice**. *Each time:* `hostname` and `getent hosts "$(hostname)"` give the new name, `sudo true` prints no warning, the SSH host keys are the same, and `cloud-init status` has no errors. Do it on Debian 13 and on Ubuntu 26.04.
3. **OPNsense.** Rename a host alias and a port alias that a rule uses, through Terraform. *Plan:* updates only. *Then:* the rule still names both. Time how long until the alias has the new name's address. The runbook's rule is off, so no traffic is sent through it: the first rename of a real instance with a rule shows that.

### Results (owner, 2026-12-22, Debian 13, Terraform 1.17.3)

All three passed. The spike's log is on [#401](https://github.com/hostilecity/op-works/issues/401).

- **vSphere, Terraform and DNS:** only the VM's name changed, in place. It didn't restart, the volume stayed mounted and a second plan was empty. The new DNS name had the VM's address and the old one was gone. A rebuild under the new name brought the volume back with its data.
- **Hostname:** right before a restart and after two, with `/etc/hosts`, sudo, cloud-init and the SSH host keys as they should be. The build uses the same method (`tf-config/test-rename/guest.sh`).
- **OPNsense:** the aliases and the rule were renamed in place, and a second plan was empty.

**Not tried:** Ubuntu 26.04; traffic through a renamed rule, and how long OPNsense takes to resolve the new name; an imported or moved instance.

## Answered

The owner approved the suggested answer to each (2026-12-22).

1. **Backups keep the old name's folder in the bucket.** All backups stay restorable, with no new full backup. The old name can't be used for a new instance with backups while this one backs up to that folder. The folder's name goes in the services file.
2. **An instance with the GitHub runner is refused for now,** with "Remove GitHub runner first". Registering its runners again would wait for running jobs, in the middle of a rename.
3. **The owner renames the host in fleet-cmdb,** from a link on the done page. Doing it from here needs a new endpoint in fleet-cmdb.
4. **The DNS name can be changed alone,** in the same dialog. Only the DNS steps run.
5. **A protected instance can be renamed.** Protection is against being destroyed or shrunk.
6. **A new DNS name is refused while an address in Settings, Integrations uses the old one.** fleet-cmdb's own instance is the case: every agent reports to that name and would stop. The name can still change, with the DNS name kept.

## With the build

- `docs/requirements.md` and `docs/proposal.md` say "nothing that exists is renamed", and FR-2.2 says the name is also the fleet-cmdb host's: both change. FR-2.3 gains the rename.
- No ADR is reversed. ADR 0018 gains the backup folder's name if question 1 is yes, and ADR 0004 the `moved` blocks.
- `modules/cloud-init` makes the FQDN `<hostname>-vm.<domain>`, wrong after a rebuild with an edited DNS name: it takes the real one.
- [CHANGE-PAGE](change-page.md) and [CHANGE-STEPS](change-steps.md) gain a `rename` row each.

## Chosen while building

Where the code left a choice, the smallest safe one. The owner may change any of them.

- **`allow_overwrite`** may go to false with the record's replacement: Terraform doesn't read it back for an imported record.
- **The plan check allows the rebuild marker's create** (`terraform_data.rebuild`), as every other plan check does: it changes nothing in vSphere.
- **Another root's or instance's change on main that wasn't applied refuses the plan,** with Try again once it is applied. A changed output of another instance does too.
- **A new instance may not take the name of a folder another one backs up to, with backups or without,** so turning them on later can't mix the two.
- **What a rename would write is worked out again at approval and before the merge.** If a rule or a route that names the instance came or went meanwhile, it is refused, and is made again.
- **An instance that another one's older access file (`access_<name>.tf`) grants from** is refused like one with such a file of its own.
- **`modules/cloud-init` takes the DNS name and zone only when the DNS name isn't `<name>-vm`,** so no file on main changes.
- **What could stop it is looked at before the merge,** after CI passed: the console logs in to the server by the SSH host key it has pinned, runs the tunnel role's check on each tunnel, and plans the pull request merged with main as it is then. It asks Cloudflare about the new DNS name again, and looks on main for any other file that names the instance. If anything is wrong, nothing is merged.
- **A server the console never logged in to is refused,** since no key is pinned. The rename then starts its disk check, which logs in and pins the key on first use as every day's does, and says to approve again once that is done. A new instance's disks are measured right after it is made (2026-12-23), so one with no services and no volumes has its key pinned too.
- **Once merged, the server's SSH key is never trusted afresh:** only the key pinned before counts, and it moves to the new name. Until it has moved, no other run connects to the server: checks, installs and Retry say to finish the rename first. After it, until a rebuild, every run takes only the pinned key. One that couldn't be moved is pinned by hand (`docs/runbooks/console-setup.md`, Host keys).
- **A rename ends once its plans are applied.** The tunnels and the hostname are tried after that, each whatever became of the other. One that doesn't work is recorded on the change with its own Try again, which plans nothing and needs no approval. The change is applied and holds nothing, so a broken tunnel or SSH login never blocks a rebuild, a retire or any other change.
- **What is left is settled elsewhere too:** a tunnel by any services change applied to it, or when it no longer routes to the instance; the hostname by a rebuild; and the next rename takes over whatever is left.
- **The tunnel step applies main's whole tunnel role** on each tunnel, not just the one route: a cloudflared version or another route that main has and the tunnel doesn't yet goes with it.
- **Something changed by hand after the merge** stops the plan. The message names it, says to put it back in ESXi, OPNsense or Cloudflare, and never to apply main, which would apply the rename unchecked.
- **A pull request merged by hand on GitHub** is taken as merged when the rename is approved, and goes on from there. Merged at another commit than the approved one, it stops, and Try again plans main as it is and asks for a new approval.
- **Reject asks GitHub first,** which only the worker can. The rename waits, and can't be approved, until its pull request is closed. If it was merged, it isn't rejected, and Try again finishes it. If GitHub can't say, it waits as before.
- **A rename that failed or was rejected still counts as maybe merged** until GitHub said its pull request is closed, so no plan of main records its new name as another instance. The hourly sweep of pull requests asks again.
- **An old DNS name isn't free while a tunnel may still send traffic to it.** Requests and renames of other instances are refused it, with the change to finish first. After several renames, each earlier DNS name counts. The instance itself may take it back.
- **An instance can't move to another tenant while its rename has something left.**
- **A tunnel whose services file is missing on main stays left,** unless its tunnel file is gone too.
- **A plan of main that started before the rename's records changed** doesn't record either name, or the tunnels' services.
- **fleet-cmdb keeps the old host name,** so a new instance with that name and the fleet agent is told to rename the old host there, not to retire it.
- **The tunnels are skipped when the DNS name doesn't change,** and the hostname step when the name doesn't. After a change of the DNS name alone, `/etc/hosts` on the server still has the old one beside its hostname; nothing on it uses that. The next hostname step takes out every name the server had since the last one that worked.
- **A merged rename can't be rejected.** It is finished, then renamed back.
- **The change that uses the old name again writes the renamed instance's file without its `moved` block,** whatever kind of change it is.
- **Another Ansible run on the same instance, such as a backup check, isn't kept waiting** by the hostname step. The play changes only the hostname and `/etc/hosts`.
- **Retiring a renamed instance retires its fleet-cmdb host under the name fleet-cmdb has for it,** as the owner may or may not have renamed it there.
- **The hostname play checks its own result** and fails with the reason, on Ubuntu too: the hostname, `/etc/hosts`, sudo, that the server resolves its own name, and that cloud-init won't put the old one back.
- **Retry on the Name card** after a stop past the merge does what Try again on the change's page does: it asks for a new approval only when something is left to plan.
- **What failed before a rename still needs its owner after it:** it stays in the bell, and Try again goes to the instance under its new name. Another instance that has the old name since is never taken for it.
- **A resize or other change that failed under the old name** is no longer shown on the renamed instance's Settings tab. It stays in Activity.
- **Activity's Instance filters find a renamed instance's changes and runs under each name it had,** and a link with an old name leads to them. A new instance with that name has only its own. A rename is under Instances.
- **Without JavaScript** the DNS name still follows the name when it is left as it was.

## Out of scope

Changing the DNS zone, keeping the old DNS name, undo, renaming the console's own instance, a tenant or a volume.

## Acceptance criteria

- [x] The owner has approved the mockups and answered the questions, and the three spikes are recorded. Ubuntu 26.04 is not tried.
- [ ] A rename changes the name in the console, vSphere, DNS and on the server, and survives a restart; the instance doesn't restart and keeps its address, volumes and backups.
- [x] Specs show that any plan which deletes or replaces the VM or a volume is refused, for a protected instance too.
- [x] Rules in every tenant and routes on every tunnel follow the new name.
- [x] Each step that can stop says what is true, and Try again finishes it.
- [x] Past changes, runs and audit entries are unchanged.
