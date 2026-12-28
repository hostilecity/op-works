# ADR 0023: Tenants replace projects: each with its own root, legacy tenants emptied by cross-state moves, DNS zone per VM

- Status: Proposed. The owner decided points 1 to 8 on 2026-12-13 (asked for as ADR 0022; that number is Ubuntu Pro's), and the same day answered the eleven questions this ADR left open (see "Owner decisions (2026-12-13)"). Those answers added point 9 (one VM module shape) and the mapping of an ADR 0021 tenant in point 7. How each point is carried out is still proposed, for review with this ADR. Point 3 is amended by [ADR 0026](0026-tenant-rails.md) (owner, 2026-12-28: a tenant is made with one to three rails).
- Decision issue: DEC-23 (TENANT-RENAME, TENANT-CREATE, VM-ONE-SHAPE, TENANT-MOVE, VM-DNS-ZONE, LEGACY-TENANT-DELETE, CONSOLE-MOVE-RUNBOOK)
- Requirements: `FR-S.7`, `FR-6.7`, `FR-2.2`, `FR-2.3`, `FR-2.4`, `FR-S.1`, `FR-S.4`, `FR-S.6`, `FR-6.3`, `FR-6.5`, `NFR-1`
- Supersedes: parts of [ADR 0021](0021-tenants-one-vlan-each.md) (listed in "What this supersedes"), and the naming and per-root DNS zone of [ADR 0010](0010-one-terraform-root-per-project.md)
- Amends: [ADR 0004](0004-generated-terraform-and-vm-module.md) (which files the console may write and delete, and one VM module shape for every VM: point 9), [ADR 0003](0003-web-and-worker-split.md) (the move runs inside `apply`; one new job type, `abandon`, approved by the owner on 2026-12-13). Makes one exception to [ADR 0001](0001-git-is-the-source-of-truth.md), approved by the owner on 2026-12-13: abandoning a half-imported move with `terraform state rm` of exactly its import addresses (point 5).

## Context

ADR 0021 made a tenant "a project with one VLAN": a `Tenant` row keyed by a project name from `config/console.yml`, whose VLAN is added to that project's existing Terraform root. A legacy VM joined its project's tenant by an in-place edit: the same root changed the VM's network card, restarted it and updated its DNS record.

On main today (2026-12-13):

- The four VM roots are `tf-config/projects/{homealert,fleet,shadetree,platform}/`, with state under `projects/<name>`.
- `tf-config/generated/tenants.tfvars` is empty (`tenants = {}`), so no project has a VLAN yet.
- The console calls them projects. The `projects` controller and the PROJECT-PAGES pages (#234) are built, and `Projects.vm` reads the list from `config/console.yml`.
- Every VM root declares `cloudflare_zone_id`, set once in `tf-config/shared.tfvars` (hostilecity.net). Every instance file passes `zone_id = var.cloudflare_zone_id`.

The owner reconsidered on 2026-12-13. A tenant should be the unit itself, with its own root, not a VLAN bolted onto a project. The four projects should stay as they are until emptied, with no VLAN added in place. VMs should leave them one at a time into new tenants. And a VM's DNS zone shouldn't depend on where it lives.

## Decision

### 1. "Project" becomes "tenant", everywhere

- **The rename.** The console's screens, its code (models, controllers, routes, job parameters, columns) and the docs say "tenant" where they meant this concept. "Project" stays only in the legacy roots' paths and state prefixes (point 2) and in historical records (audit entries, closed pull requests).
- **Two kinds of tenant.**
  - The four existing projects, homealert, fleet, shadetree and platform, become **legacy tenants**. Their roots stay at `tf-config/projects/<name>/` with state prefix `projects/<name>`, so no state moves for the rename. Their hand-written files change once, by hand, in VM-DNS-ZONE's pull request, before TENANT-CREATE:
  - `cloudflare_zone_id` goes (point 6);
  - `providers.tf` stops passing `tenant_port_group = var.tenants["<name>"]`, and `variables.tf` drops the `tenants` variable. Otherwise a new tenant called fleet would hand its port group to `projects/fleet`. The owner accepted this hand edit on 2026-12-13. One exception: a legacy root that holds VMs of an ADR 0021 tenant mapped by the key migration keeps both lines until those VMs have moved out (point 7).
  - **New tenants** are made from the console (point 3).
- **One root and one state per tenant**, as ADR 0010 requires: legacy at `tf-config/projects/<name>/` (`projects/<name>`), new at `tf-config/tenants/<name>/` (`tenants/<name>`).
- **The two system roots stay.** `tf-config/projects/network/` (ADR 0016) and `tf-config/projects/host/` (ADR 0021 section 6) aren't tenants and keep their paths. `network` and `host` are reserved and can't name a tenant.

### 2. Legacy tenants are never converted

- **No VLAN in place.** A legacy tenant never gets a VLAN, a /28 or a posture. Create tenant never offers one, and the `tenants` table holds no network objects for one.
- **Its VMs leave one at a time** by moving into a new tenant (point 5). Each move changes the VM's subnet and address.
- **Nothing new goes in.** No VM is requested into a legacy tenant (as ADR 0021 already has it for the legacy /24s), and no VM moves into one.
- **Emptied, it can be deleted** (LEGACY-TENANT-DELETE), which removes its root (point 3, "Deleting").

### 3. Creating a tenant

**Input.** A name and a posture (protected, public or private). Nothing else: the posture's next free VLAN ID and /28 are allocated as in ADR 0021 section 2.

**What it makes.** ADR 0021 section 5's mechanism, unchanged in kind:

- **The network objects:** the ESXi port group `t_<name>`, the OPNsense VLAN device, the interface `t_<name>`, Kea's subnet for the /28, the alias `opw_t_<name>`, and the posture rules and baseline.
- **Its VM root,** a generated, empty root at `tf-config/tenants/<name>/`, written in change 1:
  - `backend.tf`: the state bucket, prefix `tenants/<name>`;
  - `providers.tf`: vSphere, Cloudflare, and `modules/placement` with this tenant's port group from the tenants file;
  - `variables.tf`: as a legacy root's, without `cloudflare_zone_id` (point 6).

  Each file carries the generated header and checksum (FR-2.4). The console writes only generated files (ADR 0004), so the root has no hand-written file. A note for a tenant's VMs goes on the tenant's page, not in a README in its root.

**The two steps of ADR 0021 section 5 still apply.**

1. **Change 1 (`tenant`, step `create`)** adds the tenant to `tf-config/generated/tenants.tfvars` without `interface`, and writes the VM root. Its plan covers three roots under one approval and one fingerprint (`Runs::CombinedPlan`):
   - the host root: the port group, and nothing else;
   - the network project: the VLAN device, and nothing else;
   - the new VM root: no changes.

   They apply in that order. The VM root's apply only writes its first, empty state, which proves the state account can write `tenants/<name>`.
2. **The worker assigns the interface** (`tenant_assign`), or the owner does it by hand on the fallback.
3. **Change 2 (step `assign`)** sets `interface`, which adds Kea's subnet, the alias and the rules.

**Tenants are database rows,** not `config/console.yml` entries, so creating one needs no restart. A `tenants` row holds:

- its key and name, and whether it's legacy;
- its root path and state prefix;
- for a new tenant: its posture, VLAN, /28, interface and state (`creating`, `awaiting_assignment`, `ready`, `deleting`).

The posture pools, VLAN ranges and reserved ranges stay in `config/console.yml` (ADR 0021 section 2). Its `projects:` list goes: the key migration (point 7) makes the legacy rows.

**Refusals.** Create tenant is refused, with the reason, when:

- the name isn't 1 to 24 lower-case letters, digits and hyphens starting with a letter;
- the name is reserved (`legacy`, `network`, `host`, `new`);
- a non-legacy tenant has the name, in any state (deleting included). Names can't hold an underscore, so two names never make the same `t_<name>`;
- the posture is full: no free VLAN ID in its range or no free /28 in its pool;
- another tenant is being created or deleted, or a tenants-file change is open (one at a time, ADR 0021 section 5).

A legacy tenant with the same name is not a refusal (point 7).

**Deleting a new tenant** runs ADR 0021 section 5's deletion. Its last change, which removes the VLAN device and port group, also deletes the VM root's generated files. It's refused while the tenant has a VM, a request or a move in either direction, while its root's state holds any resource (the worker checks with `terraform state list`), or while a tidy change of a move (point 5) names its root. The state object stays in the bucket, empty. The console never deletes bucket objects; the owner may.

**Deleting an emptied legacy tenant** (LEGACY-TENANT-DELETE) is one change that removes the whole folder `tf-config/projects/<name>/`, hand-written files included. This is the one place the console removes files it didn't generate (amends ADR 0004). It removes the folder whole and never edits a file in it. The owner allowed this on 2026-12-13, on two conditions: the root's state is empty, and the deletion goes through a reviewed pull request that the owner approves. It's refused unless:

- no instance of the tenant is current, and no change on its root is pending;
- the root's state holds no resource, checked with `terraform state list` under the root's lock;
- the root's last plan shows no changes, and the folder holds no `instance_*`, `import_*` or `removed_*` file;
- the console's own VM isn't in it (platform, until CONSOLE-MOVE-RUNBOOK's move is done).

The change has nothing to apply. Once merged, the tenant's row is marked deleted, not removed, so its runs, changes and audit entries keep their name and Legacy tag. The empty state object stays in the bucket.

### 4. Requesting a VM

Request VM starts on a ready new tenant's page, as PROJECT-PAGES has it, and writes `tf-config/tenants/<name>/instance_<vm>.tf` (and its services file) into that tenant's root, as today. On a legacy tenant's page it isn't offered (point 2). The form gains the DNS zone (point 6) and refuses a name used anywhere (point 8).

### 5. Moving a VM into another tenant crosses states

Moving a VM is a change of kind `move`, from the VM's Settings tab. It takes the VM out of its tenant's root and into the target tenant's root without recreating it.

**This replaces today's in-place "Move to tenant"** (ADR 0021 section 4, ACCESS-SEGMENTS part 3), which wrote the VM's instance file again with `network = "tenant"` in the same root. That move needed the VM's own project to have a tenant, and no legacy tenant will ever have one. So the in-place move's code goes: `MoveRequest`'s same-root write and `Runs::ApplyJob#finish_move`'s single-root path. `Generated::InstanceFile::TENANT` and the placement output `tenant_network_id` stay: Request VM uses them for every VM in a tenant root (`VmRequest`, `Runs::TerraformPlan::NETWORK_REFERENCE`), and a moved VM's file uses them too.

**What can be a target.** Any ready new tenant other than the VM's own, with an address free in its /28. A legacy tenant is never a target. Moves between two new tenants work the same way as moves out of a legacy one.

**The one reviewed change.** One pull request, one commit, one approval. Its files:

- **Target root** (`tf-config/tenants/<target>/`):
  - `instance_<vm>.tf`: the VM in the one VM module shape (point 9), on the target's port group (`network = "tenant"`), with the same name, size, `dns_zone` and `dns_name`, and `disk_label = "Hard disk 1"` (below). It has no `ovf_path` and no cloud-init module: the VM is imported here, not created.
  - `import_<vm>.tf`: two `import` blocks. One is for the VM at `module.<vm>.vsphere_virtual_machine.this` (`id = "/ha-datacenter/vm/<vm>"`). The other is for its record at `module.<vm>.cloudflare_record.this[0]`, with ID `<zone id>/<record id>` read from the source state, at the same address, when the change is proposed.
  - the services file `instance_<vm>.services.yml`, moved from the source root.
- **Source root:** `instance_<vm>.tf` deleted, and `removed_<vm>.tf` with `removed { from = module.<vm>  lifecycle { destroy = false } }`.
- **Network project:** the VM's access file `access_<vm>.tf` rewritten for its new tenant, as `AccessRequest.follow_move!` writes it. Its egress becomes the target tenant's, except egress another VM of the target already holds, which is the same rule (`AccessRequest#held_elsewhere?`). This replaces ADR 0021's separate follow-up change.

**The one shape.** After VM-ONE-SHAPE every VM, created, imported or moved, is written in the same module shape (point 9), so a moved VM is no different afterwards:

- its disk label is `"Hard disk 1"`, whatever the source's was: on import the provider labels the disk as vSphere does, not from the configuration, so a created VM's `"disk0"` doesn't carry over (confirmed by step 7 of the spike, #239);
- its cloud-init module and token variable go, since they matter only at creation;
- Resize changes its CPU, memory and disk like any other VM's, and the "grows inside the guest" flag (`instances.guest_grows_disk`) moves with its instance row in step 5.

**The plans and the approval.** At proposal the worker plans the three roots, each with its own credentials and in a directory of its own (NFR-1, below). One fingerprint over the three binds the approval, as `Runs::CombinedPlan` does for a tenant's change 1. The plan refusals are checked at proposal, at the apply's re-plan and again at each resume:

- **Target root:** only the import of exactly `module.<vm>.vsphere_virtual_machine.this` and `module.<vm>.cloudflare_record.this[0]`, with the IDs in `import_<vm>.tf`; an in-place update of the VM limited to its `network_interface`; and an in-place update of the record limited to `content` (or `content` unknown) and `allow_overwrite`: the import doesn't read those two back, so it plans them with the same value (VM-ONE-SHAPE's spike step 7, #239). Any create, destroy or replace, or any other address, is refused.
- **Source root:** only `forget` of resources under `module.<vm>`. Any destroy, or any other change, is refused.
- **Network project:** only rules for the VM's own egress, compared with what the two tenants already hold.
  - It may create the target tenant's rule only for egress no other VM of the target holds.
  - It may delete the source tenant's (or legacy network's) rule only for egress no other VM of the source holds (`AccessRequest#tenant_egress`).
  - Anything on another interface, alias, Kea or another tenant's objects is refused.

**The run, in order.** The owner listed four steps: import, `removed`, switch the network card, then move the files. Importing and switching the card are one apply here. A separate import would need state written outside a reviewed plan (ADR 0001). The target's approved plan is imports plus the in-place card change, and the fingerprint covers both (FR-S.2). The owner approved this order on 2026-12-13: the import and the card's switch in one reviewed apply of the target's plan, then the source's forget. So the run is:

1. **Apply the target root** (`target_applied`). The worker re-plans all three roots from the merge commit and checks the fingerprint is the approved one. Then it applies the target's saved plan: it imports the VM and its record, and moves the VM's card to the target tenant's port group in place.
2. **Apply the source root** (`forgotten`). The saved plan only forgets `module.<vm>`: `removed { destroy = false }`. The source file is deleted, so the source can plan nothing else.
3. **Apply the network project** (`network_applied`). The VM's egress rules move to the target.
   - This comes before the restart, so the target's rules exist before the VM has an address there.
   - The source's rules go in the same apply. From step 1 until its restart the VM has its old address on the new VLAN, where it reaches nothing anyway.
   - So once it has its new address, its egress is in place.
4. **Restart, address, DNS** (`addressed`, `dns`). The worker restarts the guest (`VirtualMachine.Interact.Reset`; by hand if refused, as today) and waits for an address in the target /28. A VM whose guest already reports an address in the target /28 isn't restarted: that's a VM of a mapped ADR 0021 tenant, already on its port group (point 7). Then a plan targeted at `module.<vm>.cloudflare_record.this` applies the record's new address, as ADR 0021 section 4's second plan did. The DNS name doesn't change (point 6).
5. **Move the records** (`done`).
   - In one transaction, the console's records keyed by tenant move to the target: the instance row, its services and backup policy (`instance_services`), and its backup, service and size history (`backup_checks`, `service_checks`, `size_samples`).
   - Backups in the bucket are keyed by the VM's name (pgBackRest's `/pgbackrest/<vm>`), so nothing moves there.
   - Runs and changes keep the tenant they ran in.

The change is then applied, and the holds lift. The run logs what may still hold the old address (`MoveRequest::HOLDERS`: fleet-cmdb's host record, SSH known_hosts, Kamal hosts and GitHub variables). It also logs when OPNsense's host alias will have followed the record: within its time to live, an hour, which the run doesn't wait out (ADR 0021 section 4).

**Tidy.** After step 5 the worker proposes a tidy change that deletes `import_<vm>.tf` (target) and `removed_<vm>.tf` (source). Both roots must plan no changes. The owner decided on 2026-12-13 that it needs the owner's approval but no second factor, since both plans are empty: the approval is refused, and asks for nothing more, if either plan isn't empty. Until it's applied:

- requesting or moving a VM of that name into either root is refused, since a `removed` block naming an address in the configuration is an error;
- retiring or resizing the moved VM is refused, since a retire would leave an `import` block for a VM that's gone.

**Holds.**

- **Accepted by the owner** on 2026-12-13: a move holds the target, source and network roots, so one move runs at a time and access changes wait for it.
- **Where they live.** A move holds three roots: the target, the source and the network project. The network project has no `tenants` row, so holds live in a table of their own, `root_holds`: root path (unique), the holding change, and since when. A second hold on the same root fails in the database, not only in code. One table covers every root, system roots included, so a later multi-root change can use it.
- **When.** At proposal the move is refused while any change on any of the three roots is open, and the same check runs again at approval. The holds are taken at merge, in the merge's transaction, after the check passes once more. They aren't taken at proposal, so a move waiting for review doesn't block other work.
- **While a root is held:**
  - every other change's apply on it is refused ("held by move #N: resume or finish it first");
  - no change for it can be proposed, since main already has the move's import, removed and access files, which another apply would run out of order;
  - refresh plans still run, read-only;
  - instance sync neither drops the VM from the source nor adds it to the target until step 5.
- **Advisory locks** (`TerraformLock`) are taken in a fixed order, source, target, network, for each step's apply. Terraform's state lock stays the backstop.
- **Lock keys** become root paths (`terraform:tf-config/tenants/web`), not bare names, so a new tenant and a legacy tenant of the same name never share a lock.

**Failure and resume.** The change records each finished step in `move_step`. A run that stops leaves the change failed and merged, with the step that stopped and why. **Resume** (in place of "Plan again" for a move) starts a new `apply` run. The run takes the locks, re-plans what's left, checks those plans against the refusals above, and goes on from the first step not done. It needs a second factor like any apply. Main can't have changed under the held roots, so no fresh approval is needed. If main changed a held root anyway (a pull request merged by hand), resume refuses and says so. (Amended by [ADR 0006](0006-operator-authentication.md), 2026-12-22: see FR-S.2 for when a new code is needed.)

| Step | If it fails | Resume |
|---|---|---|
| 1. Target apply | Either nothing was imported, or the VM (and perhaps the record) was imported but the card's update failed, so the VM is in both states with its card on the source network. The TENANT-MOVE spike confirms an import stays in state when the update in the same apply fails. | Re-plans the target (whatever import is left, plus the card) and applies it. |
| 2. Source forget | The VM is in both states, its card already on the target. Neither root can apply (held), so neither changes it. | Re-plans the source (forget only) and applies it. |
| 3. Network | The VM's egress rules are still the source's. | Re-applies the network plan. |
| 4. Restart, address | The VM is on the target port group with no address in the /28 within 15 minutes (a static address, Kea not serving, the guest not restarted). | Waits again, after the owner has looked. |
| 4. DNS | The record still holds the old address; grants by DNS name lag. | Re-runs the targeted record plan and apply alone. |
| 5. Records | Records move only in the transaction, so all or none. | Runs the transaction again. |

**Revert and abandon: the ways out.** A move closed before its merge is closed like any change. Once merged, main holds its files:

- **Revert** proposes a change that puts both roots' files and the access file back as they were. It's offered only while the target's `terraform state list` holds nothing under `module.<vm>`, which the worker checks under the target lock: a step 1 that imported nothing. Its plans must show no changes, and once it's applied the holds lift.
- **Abandon** (approved by the owner on 2026-12-13 as a console run). A step 1 that imported part or all of the VM, with the card still on the source port group in vSphere, can't be reverted by a plan: the target state holds addresses the source also holds. Abandon runs `terraform state rm` of exactly the addresses in `import_<vm>.tf` that the target state holds, under the target lock, as a worker run of its own (`abandon`). The owner starts it, with a second factor. Revert is then offered. This is also the exit when the post-import plan keeps failing the refusals. It writes state outside a reviewed plan: the one exception to ADR 0001 this ADR makes, limited to those addresses, that root and that moment.
- **After step 2** the VM is in the target alone, and neither way out is offered: the move can only be resumed. Moving the VM back is a new move, possible only if its old tenant is a new one. A VM that came from a legacy tenant can only move on to another tenant.

**Refused at proposal**, each with the reason in place of the button:

- the target isn't ready, is full (13 VMs, requests and moves under way counted), is the VM's own tenant, or is legacy;
- the VM isn't created yet, or is powered off;
- any change is open on the source root, the target root or the network project (the VM's own and its access file's included), or any of them is held;
- a tidy change is pending for this VM's name;
- the VM is the console's own (`config/console.yml` `console_vm`), so it moves by hand (CONSOLE-MOVE-RUNBOOK);
- its instance file is hand-written: convert it first, as ADR 0021 section 4 has it;
- its guest tools report a static address;
- it owns persistent volumes (ADR 0017): their disks are resources in its root, and moving them is left to a later decision;
- it has grants on it that the target's posture doesn't take (ADR 0021 section 2);
- it's the instance source of grants on other VMs (only possible from a legacy tenant): grant from its tenant on each and revoke these first, as today.

**Warned, not refused** (the owner accepted warning, not refusing, for the target's egress on 2026-12-13):

- Grants from its current tenant on other VMs no longer cover it once it moves.
- Its current tenant loses any egress only its access file declared.
- **The target tenant's other VMs gain its egress.** A tenant's egress is one rule per tenant, since OPNsense can't tell its VMs apart, so every VM already in the target can reach what this VM may reach.
- VMs it shared a legacy /24 or a tenant with stop reaching it without crossing OPNsense.

**NFR-1: each root gets only its own credentials.**

- The two VM roots get the VM integration's vSphere account, the Cloudflare token and the state bucket key. They never get the OPNsense key or `op-works-net`.
- The network project gets the OPNsense key and the state bucket key.
- Each root is planned and applied in its own environment and directory, so no root's tree holds another's saved plan, as ADR 0021 part 1 built for change 1.
- All run as the worker's one user, so main's reviewed code is still trusted not to read across them. That risk remains, as NFR-1 already says.
- The state bucket key reaches both VM roots' prefixes: one key can't be limited to one root's prefix here.

**The console's own VM still moves by hand.** It runs the worker that would apply the move, and step 1 would cut that run off. `docs/runbooks/move-console-to-tenant.md` describes ADR 0021's in-place move. CONSOLE-MOVE-RUNBOOK rewrites it for a cross-state move: the same files and the same applies in the same order, run by `tf-config/bin/tf` from another machine, then the restart, DNS and checks. Until then its Settings tab keeps refusing the move with a link to the runbook, marked as being rewritten.

### 6. The DNS zone is per VM, independent of the tenant

- **Each instance file names its zone,** for example `dns_zone = "hostilecity.net"`.
- **The VM module looks it up.** `modules/vm` and `modules/vm/imported` take `dns_zone` in place of `zone_id`, and look the zone up by name with Cloudflare's `cloudflare_zone` data source (provider `~> 4.0`: `name = var.dns_zone`). In `modules/vm` the data source takes the record's `count`, so it's skipped when `dns_record` is false (the image test boot). In `modules/vm/imported`, neither the data source nor the record has a `count`, so the record's address stays `cloudflare_record.this`, not `this[0]`, in that conversion. VM-ONE-SHAPE later moves it to `this[0]` with `modules/vm`'s existing `moved` block (point 9).
- **The root variable goes.** Every root's `cloudflare_zone_id` variable goes, the four legacy roots', `network`'s and `host`'s included, and so does its value in `tf-config/shared.tfvars`. `platform/spike.tf` passes `dns_zone` too.
- **The token.** It needs Zone Read on each zone as well as DNS Edit, since the lookup lists zones. The owner approved adding Zone Read on 2026-12-13. The integration check proves both, records the zones it reached, and still refuses a zone outside its list (NFR-1).
- **Request VM** offers the zones the Cloudflare token reached at its last passing check. One zone is preselected; with more than one, none is, and a request without one is refused ("Choose a DNS zone"). The record is `<name>-vm.<zone>` unless the instance sets `dns_name`. Since 2026-12-23 every new one does, as `<name>` (owner, HOSTNAME-FIELD).
- **The conversion** (VM-DNS-ZONE) is one pull request across every root, made by a rake task that renders each instance file with the console's own generator, so every checksum is the console's. Each file gets its root's current zone by name: the zone whose ID is `cloudflare_zone_id` today, which is hostilecity.net for all four. The module change, the variable's removal and the files land in that one commit. Each root's plan on the pull request must show no changes before it merges: the looked-up ID is the same, so the record doesn't change.
- **A move doesn't change the DNS name.** The target file keeps `dns_zone` and `dns_name`; only the record's address changes (point 5, step 4).
- **Changing a VM's zone** later isn't part of this decision. It would replace its record.

### 7. Same names allowed, through internal keys

- **A new tenant may share a legacy tenant's name.** The internal key is the plain name for a new tenant and `legacy/<name>` for a legacy one, for example `fleet` and `legacy/fleet`.
- **On screen** both show the name. A legacy one carries a "Legacy" tag wherever its name appears: lists, headers, filters, breadcrumbs, run and change titles.
- **URLs** are `/tenants/<name>` and `/tenants/legacy/<name>`. `/projects` and `/projects/<name>` redirect (301) to `/tenants` and `/tenants/legacy/<name>`: every old project was legacy.
- **Only new tenants own network objects** (`t_<name>`, `opw_t_<name>`, the VLAN and the port group), so nothing clashes in ESXi or OPNsense. The tenants file is keyed by the plain name, and holds new tenants only.

**The key migration (TENANT-RENAME)** runs once, in one transaction:

1. **Refusals.** It stops, changing nothing, if:
   - a `tenants` row is part-way through a step (`creating` or `deleting`), or a tenant change is open: finish or cancel it first;
   - any run is queued or running;
   - two current instances share a name (point 8).
2. **An ADR 0021 tenant is mapped, not refused.** The owner kept ACCESS-SEGMENTS' Create tenant on (2026-12-13), so a project may have a tenant when the migration runs. Each such row (state `ready` or `awaiting_assignment`) becomes a **new tenant with the project's name**:
   - key and name `<p>` (the plain name), not legacy; its posture, VLAN, /28, interface and state kept; root `tf-config/tenants/<p>/` and prefix `tenants/<p>`, with its root marked not written yet.
   - **Nothing changes in ESXi, OPNsense or the tenants file.** ADR 0021 named the objects after the project: `t_<p>`, `opw_t_<p>` and the tenants file key `<p>`. Those are exactly the names a new tenant `<p>` owns (point 7), so the network side is already right.
   - The project still becomes legacy tenant `legacy/<p>` like every project, and its rows are rewritten as below. The tenant's own changes and runs (`kind: tenant`, `tenant_assign`) are rewritten to the plain key `<p>`, not `legacy/<p>`.
   - **Its VM root is written later.** Request VM is refused for it ("its VM root isn't written yet") until TENANT-CREATE's one-change "Write its root" makes the generated, empty root, whose plan must show no changes. Between TENANT-RENAME and TENANT-CREATE no VM can be requested anywhere, as for any tenant.
   - **VMs already requested into it** have their files in `tf-config/projects/<p>/` with `network = "tenant"`. They stay there, as VMs of `legacy/<p>` on tenant `<p>`'s VLAN. That root keeps passing `tenant_port_group = var.tenants["<p>"]` to `modules/placement`, which is tenant `<p>`'s own port group (point 1's exception). Each leaves by a TENANT-MOVE into tenant `<p>`: the card's update is empty (same port group), the egress rules don't change (already tenant `<p>`'s), and step 4 skips the restart because the address is already in the /28. Once none is left, a reviewed hand edit removes the two lines. Tenant `<p>` can't be deleted while a legacy root still passes its port group.
   - Why this is safe: nothing is renamed or recreated outside the database, and the one shared line (the port group pass-through) names the mapped tenant itself, whose name no other tenant can take.
3. **Columns renamed and values rewritten.** A value in `homealert`, `fleet`, `shadetree` or `platform` becomes `legacy/<value>`, except the mapped tenant's own rows above. The system roots `network` and `host` stay as they are.

   | Table | Column today | Becomes | Notes |
   |---|---|---|---|
   | `instances` | `project` | `tenant` | unique index (`tenant`, `name`) kept; a unique index on `name` among current instances added (point 8) |
   | `instance_services` | `project` | `tenant` | services, inputs and backup policy |
   | `backup_checks` | `project` | `tenant` | |
   | `service_checks` | `project` | `tenant` | |
   | `size_samples` | `project` | `tenant` | |
   | `runs` | `project` | `root` | a tenant key, `network` or `host`; `parameters->'project'` renamed `tenant` (or `root` for `terraform_project` parameters) with the same rewrite |
   | `change_requests` | `project` | `root` | the root a change plans first, the target for a move; `files[*].tenants.project` renamed `tenant`, same rewrite; a move adds `source_root` |
   | `alerts` | `key` | `key` | keys `sizes.<project>.<vm>.*`, `backups.<project>.<vm>` and `restore_test.<project>.<vm>` drop the tenant, since VM names are unique (point 8) |
   | `tenants` | `project` | `key` | reshaped: `key`, `name`, `legacy`, `root`, `state_prefix`, `root_written`, `deleted_at`; network columns nullable; the four legacy rows inserted, any ADR 0021 row mapped (step 2) |

4. **The audit log isn't rewritten.** It's append-only, and the database refuses updates (FR-S.4). The migration records one audit event, "tenants.renamed", with the mapping, mapped tenants included. The audit page shows a plain legacy name in an entry from before that event as the legacy tenant.
5. **Configuration.** `config/console.yml` loses `projects:`. `console_vm` becomes `{ tenant: legacy/platform, name: console }`, and `imported_instances` is keyed by legacy keys. The boot check refuses a leftover `projects:` key.
6. **Ansible.** `ansible/inventory.py` walks `tf-config/tenants/*/` as well as `tf-config/projects/*/` (skipping `network` and `host`). Groups become `tenant_<name>` and `tenant_legacy_<name>`, and the host variable `instance_project` becomes `instance_tenant`.
7. **What needs no rewrite.** Access files, `change_requests.target_path`, `audit_events.target_label` and Solid Queue's keys stay as they are; TENANT-RENAME's spec says why for each. Two hard-coded uses change: instance sync's `"platform"` reads `console_vm`, and the fleet agent version's root becomes the console's tenant root.
8. **Reversible** while no tenant has been created since and no mapped tenant's root is written, and no legacy row is deleted. The down migration turns a mapped tenant back into its project's row and rebuilds the alert keys with the tenant.

### 8. VM names are unique across all tenants

A VM's name is its vSphere VM name, its hostname, its fleet-cmdb host and its access file's name (`access_<vm>.tf`, in the one network project). So:

- Request VM refuses a name that any current instance in any tenant has, or that any pending request or move has, and says where: "web is a VM in tenant shadetree (Legacy)", with a link. ADR 0015's fleet-cmdb host check and the DNS check still apply.
- A move keeps the name, so it never collides.
- The database backs this with a unique index on `instances.name` among current instances.

### 9. One VM module shape for every VM

The owner decided on 2026-12-13 that a created VM and an imported VM are treated exactly the same: Terraform manages CPU, memory and disk growth the same way for a VM the console created, one imported in #102 and one moved here (VM-ONE-SHAPE, before TENANT-MOVE). So `modules/vm/imported` goes, and every instance file calls `modules/vm`.

**What differs today.** All seven instance files on main use `modules/vm/imported`; `modules/vm` is used only by `platform/spike.tf` (off) and the image test boot.

| | `modules/vm` (created) | `modules/vm/imported` |
|---|---|---|
| VM resource | `vsphere_virtual_machine.this` | `vsphere_virtual_machine.vm` |
| Record | `cloudflare_record.this[0]` (`count` on `dns_record`) | `cloudflare_record.this` |
| `datacenter_id` | set | unset: the provider refuses it without `ovf_deploy` (review R103-2) |
| Source | `ovf_deploy` from `ovf_path`; `clone` from `template_uuid` (needs vCenter, never used) | none |
| Disk label | `"disk0"` | `"Hard disk 1"`, as vSphere names it |
| `ignore_changes` | `extra_config` | `extra_config`, `disk` and the three controller counts |

Because `disk` is ignored, an imported VM's disk never changes through Terraform: a resize that grows one today merges a file whose plan changes no disk.

**What the provider does** (read in `vmware/terraform-provider-vsphere`'s source, 2026-12-13):

- every `ovf_deploy` field is `ForceNew`, so dropping the block from an existing VM's configuration plans a replacement unless it's ignored;
- while `ovf_deploy` is in the configuration, every plan checks that the local OVA exists, and the provider skips its disk diff checks. Spike step 6 (#239) showed that dropping `ovf_path` from the file, with `ovf_deploy` ignored, stops the check: the plan ran with the OVA gone;
- `datacenter_id` is refused without `ovf_deploy`;
- a change to a disk's `keep_on_remove` alone is still an in-place update in the plan (it's a Terraform-only attribute);
- on import, a disk takes vSphere's own label, `"Hard disk 1"`, not the configuration's (confirmed by step 7 of the spike, #239).

**The shape** (`tf-config/modules/vm`):

- **One resource, `vsphere_virtual_machine.this`,** with the placement, CPU, memory, guest ID and network card as today.
- **`datacenter_id = var.ovf_path == null ? null : var.placement.datacenter_id`:** set only with an OVF source, and ignored afterwards.
- **`ovf_deploy` only at creation.** The dynamic block from `ovf_path` stays, and `lifecycle.ignore_changes` lists `ovf_deploy` and `datacenter_id`, so no later edit can replace or touch an existing VM through them. A created VM's file keeps its `ovf_path` literal. The provider checks the OVA on every plan while the block is in the VM's configuration, so the OVA stays on the worker while that VM exists, and image retirement keeps refusing an OVA that a file names (as today). Dropping `ovf_path` would free the OVA (spike step 6), but that plan's other changes weren't recorded, and the console reads a VM's image from the literal: keeping it is the safe default, and freeing the OVA of a VM that stays in its root is a later decision, made after a no-change plan without it is recorded on the homelab. A move frees it, since the moved file has none. Imported and moved VMs have no `ovf_path`. `clone`, `template_uuid` and the precondition between them go.
- **One disk, `label = var.disk_label`, `size = var.disk_gb`, `io_share_count = 1000`.** `disk_label` is a required variable, `"disk0"` or `"Hard disk 1"` (a validation). `keep_on_remove` is left unset (false), which is what both shapes' states hold today; the spike confirms it. Because the provider matches disks by label, the console never guesses a label: it reads it from state.
- **`ignore_changes = [extra_config, ovf_deploy, datacenter_id, scsi_controller_count, sata_controller_count, ide_controller_count, nvme_controller_count]`.** `disk` is no longer ignored, for any VM. Controllers are never managed through Terraform here.
- **The record keeps `count = var.dns_record ? 1 : 0`,** for the image test boot.
- **Two `moved` blocks** inside the module: the existing `cloudflare_record.this` to `this[0]`, and a new `vsphere_virtual_machine.vm` to `vsphere_virtual_machine.this`. A `moved` block whose `from` isn't in state does nothing, so the same module takes both kinds of state. They stay, so a state restored from an old backup still converts.

**A disk check on every plan.** A label that didn't match state would plan the disk's deletion. So `Runs::TerraformPlan` refuses, for every change, an update to a `vsphere_virtual_machine` whose `disk` differs in anything but a larger `size` of a disk with the same label.

**The conversion.** One pull request, made with the console's generator (`bin/rails vms:convert_one_shape`), as VM-DNS-ZONE's is:

- each of the seven instance files gets `source = "../../modules/vm"` and `disk_label = "Hard disk 1"`, read from its state;
- any file of a VM the console created gets `disk_label = "disk0"`, and keeps its `ovf_path`, cloud-init module and token variable;
- `platform/spike.tf` and `tf-config/test-boot` pass `disk_label = "disk0"` by hand;
- `modules/vm/imported` is deleted.

Each root's plan on the pull request must show only moves (`module.<vm>.vsphere_virtual_machine.vm` to `this`, `module.<vm>.cloudflare_record.this` to `this[0]`): 0 to add, change or destroy. The console reads a moved resource as a `no-op`, so its "No changes" holds. A created VM's plan shows nothing at all.

**The console.**

- `Generated::InstanceFile` writes one `source` and a required `disk_label` for every file, and still writes `ovf_path`, `guestinfo`, the cloud-init module and the token variable only for a VM it requests.
- `Runs::TerraformPlan` matches `modules/vm` only, reads `disk_label` from the file and from state (`disk[0].label`), and keeps it on the instance.
- `VmRequest` writes `disk_label = "disk0"`.
- `ResizeRequest` grows any VM's disk. The planned refusal of disk growth for imported-shape VMs isn't built. `grows_in_guest?` reads a new `instances.guest_grows_disk`, set when the creating request is applied and moved with the row by a move. An imported or moved VM that didn't come from the console's image is false, so the form points to the README's disk-resize runbook for the filesystem, as it does today for an image without the grow-root timer.
- `MoveRequest` writes this shape (point 5).

**Proved first.** VM-ONE-SHAPE starts with a spike in a test root, with one VM created from the current OVA through today's `modules/vm` and one imported through today's `modules/vm/imported`. It must prove a no-change conversion of each and a disk grow on each (an in-place update of `disk[0].size` only, same vSphere UUID). It also records the states' `keep_on_remove`, what a wrong label plans, and whether a created VM's plan still checks the OVA once `ovf_path` is dropped under `ignore_changes`. That last one only informs a later decision; it doesn't block. If a conversion or a grow fails, VM-ONE-SHAPE stops and the owner decides again, and TENANT-MOVE stays blocked.

## Owner decisions (2026-12-13)

The owner answered this ADR's eleven open questions on 2026-12-13:

1. **State prefix: approved.** The state bucket account's access widens to `tenants/` as well as `projects/`, and the integration's prefix becomes a list (TENANT-CREATE).
2. **Cloudflare token: approved.** It gains Zone Read on each zone, beside DNS Edit (point 6, VM-DNS-ZONE).
3. **Disks: not accepted as proposed.** Moved VMs won't be in an imported shape whose disk is grown by hand. A created VM and an imported VM are treated exactly the same: one VM module shape for every VM, with CPU, memory and disk growth managed the same way (point 9, VM-ONE-SHAPE, which TENANT-MOVE now waits for). `ResizeRequest` won't refuse disk growth for any VM.
4. **Deleting a legacy tenant: allowed.** The console may delete an emptied legacy tenant's whole root folder, hand-written files included, only when its state is empty, and only through a reviewed pull request the owner approves. This is the ADR 0004 exception (point 3).
5. **One move at a time: accepted.** A move holds the target, source and network roots, and access changes wait for it (point 5, "Holds").
6. **Abandon: approved as a console run.** `terraform state rm` of exactly the move's import addresses, under the target lock, started by the owner with a second factor, then Revert. This is the ADR 0001 exception (point 5).
7. **Step order: approved.** The import and the card's switch in one reviewed apply of the target's plan, then the source's forget (point 5, "The run, in order").
8. **The tidy change** (both plans empty) needs the owner's approval but no second factor (point 5, "Tidy").
9. **The legacy `providers.tf` hand edit: accepted.** `tenant_port_group` and the `tenants` variable leave the four legacy roots in VM-DNS-ZONE's pull request, before TENANT-CREATE (point 1), except where point 7's mapping keeps them.
10. **Target egress: accepted** as a warning, not a refusal (point 5, "Warned, not refused").
11. **Create tenant stays on.** The owner chose not to turn off ACCESS-SEGMENTS' Create tenant. So TENANT-RENAME's migration maps a project's ADR 0021 tenant into a new tenant of the same name instead of refusing (point 7, step 2).

## What this supersedes

In **ADR 0021**, now marked "partly superseded by ADR 0023":

- **Section 1, "Naming (proposed)":** the console said tenant while code and Terraform kept `project`. Superseded by point 1: everything says tenant, and only legacy roots' paths keep `projects/`.
- **Section 1, "What creating a tenant means (proposed)":** a VLAN added to a project listed in `console.yml`, in a row keyed by project name, with new projects a later issue. Superseded by points 2, 3 and 7: a tenant is its own row and root, and a legacy tenant never gets a VLAN.
- **Section 1, "Network choice":** "a VM is made only in its project's ready tenant". It now reads: in the ready new tenant whose page it's requested from (point 4).
- **Section 4, "Every VM ... moves into its project's tenant by hand from its Settings tab":** it moves into any ready new tenant (point 5).
- **Section 4, "Moving a VM is an edit"** (the in-place network change, the four steps and its "As built" paragraph): superseded by point 5's cross-state move. Still in force: the hand-written-file conversion first, the restart privilege, not waiting out the record's time to live, the static-address refusal and the grant refusals.
- **Section 4, the console's own move:** still by hand, but the runbook's in-place procedure is replaced by a cross-state one (CONSOLE-MOVE-RUNBOOK).
- **Section 3, "As built", the alias `opw_t_<project>`:** now `opw_t_<tenant>`, and an egress follows its VM in the move's own change, not a follow-up.

**Amended, not superseded:** section 5. Change 1 also writes the new VM root and plans it, and deletion also removes it. Sections 2, 3 (grants), 6, 7 and 8 stand as they are.

In **ADR 0010:**

- Its naming ("each project is its own Terraform root, `tf-config/projects/<project>/`") holds for legacy tenants. New tenants are `tf-config/tenants/<name>/` with prefix `tenants/<name>`.
- "Its own DNS zone" per root is superseded by point 6.
- "Resources move between states with `terraform state mv`" stays the break-glass way by hand. The console moves a VM with `import` and `removed` blocks (point 5).

In **ADR 0004:** the console may also write a new tenant's `backend.tf`, `providers.tf` and `variables.tf`, and a move's `import_<vm>.tf` and `removed_<vm>.tf`, all generated with headers. It may delete an emptied legacy tenant's whole root (point 3), only with an empty state and through a pull request the owner approves, and never edits a hand-written file. Its "vm module" is one shape for every VM: `modules/vm/imported` goes (point 9).

## Rejected

- **One shared VM root for every new tenant** (one state, a module per tenant): ADR 0010 gives each tenant its own state so a plan or a mistake in one can't reach another. A shared root would also make every tenant's apply wait on one lock.
- **Converting legacy tenants in place** (adding a VLAN to `projects/fleet` and moving its VMs inside the root, as ADR 0021 had it): the owner wants legacy space emptied, not upgraded. It would also leave four hand-written roots as tenants forever, with `projects/` paths and their own variables, beside generated ones.
- **A DNS zone per tenant:** a tenant is a network and trust boundary, not a naming one. A zone per tenant would change a VM's name when it moves, which breaks grants (by DNS name), fleet-cmdb and every client.
- **Renaming the folders and state prefixes** (`projects/fleet` to `tenants/fleet`): it moves every resource's state for a word, the risk ADR 0021 avoided, and would collide with a new tenant of the same name.
- **`terraform state mv` between pulled states** for a console move: it writes state outside an apply of a reviewed plan (ADR 0001), and a failure between the two pushes loses the VM from both states. Import and `removed` blocks put the move in the pull request, with a plan for each root.
- **The source's forget before the target's import:** for a moment the VM would be in no state, and a failure there would leave it unmanaged. (The source can't want the card back: its file is deleted, so it can only plan forget.)
- **Two VM module shapes, with a moved VM's disk grown by hand in vSphere** (this ADR's first proposal): the owner rejected it on 2026-12-13. A VM's history shouldn't decide what Terraform can change on it (point 9).
- **Refusing TENANT-RENAME's migration while any `tenants` row exists, and turning off Create tenant until then:** the owner kept Create tenant on, and a project's tenant maps cleanly into a new tenant of the same name (point 7).
- **A separate `terraform import` before the card's change,** to keep the owner's import and switch as two steps: it writes state outside an apply of a reviewed plan (ADR 0001). The fingerprint covers the target's plan, imports and card change together (FR-S.2).

## Consequences

- **The in-place move goes.** Its code (`MoveRequest`'s same-root write, `Runs::ApplyJob#finish_move`'s single-root path) and docs are replaced by TENANT-MOVE. `network = "tenant"` and `tenant_network_id` stay, for every VM in a tenant root. The legacy /24s empty only through moves into new tenants.
- **One VM shape.** Every VM, created, imported or moved, is in `modules/vm`'s one shape after VM-ONE-SHAPE, so Resize grows any VM's disk through a reviewed plan. A moved VM loses only its cloud-init module, which mattered only at creation. A created VM's OVA stays on the worker until the VM is retired or moved.
- **Two state prefixes.** The state bucket account must reach `tenants/` as well as `projects/`. The owner approved widening its IAM condition (2026-12-13), and the integration's prefix becomes a list (TENANT-CREATE). Its check lists under each and is refused outside them.
- **Terraform behaviour to prove first.** TENANT-MOVE starts in a test root (as `tf-config/test-tenants/` did). It proves:
  - one apply that imports and updates in place;
  - that an import stays in state when the update in the same apply fails;
  - a module-wide `removed` block that plans only forget;
  - the record's import to `this[0]` and the VM's to `this`, in the one shape, with `disk_label = "Hard disk 1"`, the label the import writes (confirmed by step 7 of the spike, #239);
  - the plan shapes above.
- **One move at a time** (accepted by the owner). Every move holds the network project from merge to its end, and refuses to open while any change there is open. Access changes wait for a move, and moves wait for open access changes.
- **A move takes three roots out of use while it runs.** From merge to step 5, nothing else applies on the source, the target or the network project.
- **The console's own VM** moves only after CONSOLE-MOVE-RUNBOOK rewrites its runbook.
- **A project's ADR 0021 tenant is mapped,** not lost: its network objects already carry a new tenant's names. Its VMs in the legacy root keep that root's port-group line until they move out.
- **Legacy roots stay hand-written** until deleted. A legacy root can't be deleted while `spike.tf` or anything else in it has state.
- **Old links still work.** URLs, bookmarks and CLI habits using "project" keep working through `/projects` redirects. Job parameters, columns and Ansible groups change names in one release.
