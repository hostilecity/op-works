# ADR 0023: Tenants replace projects: each with its own root, legacy tenants emptied by cross-state moves, DNS zone per VM

- Status: Proposed. The owner decided points 1 to 8 on 2026-12-13 (asked for as ADR 0022; that number is Ubuntu Pro's). How each is carried out is proposed, and the parts marked "(proposed)" await the owner's confirmation.
- Decision issue: DEC-23 (TENANT-RENAME, TENANT-CREATE, TENANT-MOVE, VM-DNS-ZONE, LEGACY-TENANT-DELETE, CONSOLE-MOVE-RUNBOOK)
- Requirements: `FR-S.7`, `FR-6.7`, `FR-2.2`, `FR-2.4`, `FR-S.1`, `FR-S.4`, `FR-S.6`, `FR-6.3`, `FR-6.5`, `NFR-1`
- Supersedes: parts of [ADR 0021](0021-tenants-one-vlan-each.md) (listed in "What this supersedes"), and the naming and per-root DNS zone of [ADR 0010](0010-one-terraform-root-per-project.md)
- Amends: [ADR 0004](0004-generated-terraform-and-vm-module.md) (which files the console may write and delete), [ADR 0003](0003-web-and-worker-split.md) (no new job type; the move runs inside `apply`)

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
  - The four existing projects, homealert, fleet, shadetree and platform, become **legacy tenants**. Their roots stay at `tf-config/projects/<name>/` with state prefix `projects/<name>`, so no state moves and no hand-written file changes for the rename.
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

**Deleting an emptied legacy tenant** (LEGACY-TENANT-DELETE) is one change that removes the whole folder `tf-config/projects/<name>/`, hand-written files included. This is the one place the console removes files it didn't generate (amends ADR 0004). It removes the folder whole and never edits a file in it. It's refused unless:

- no instance of the tenant is current, and no change on its root is pending;
- the root's state holds no resource, checked with `terraform state list` under the root's lock;
- the root's last plan shows no changes, and the folder holds no `instance_*`, `import_*` or `removed_*` file;
- the console's own VM isn't in it (platform, until CONSOLE-MOVE-RUNBOOK's move is done).

The change has nothing to apply. Once merged, the tenant's row is marked deleted, not removed, so its runs, changes and audit entries keep their name and Legacy tag. The empty state object stays in the bucket.

### 4. Requesting a VM

Request VM starts on a ready new tenant's page, as PROJECT-PAGES has it, and writes `tf-config/tenants/<name>/instance_<vm>.tf` (and its services file) into that tenant's root, as today. On a legacy tenant's page it isn't offered (point 2). The form gains the DNS zone (point 6) and refuses a name used anywhere (point 8).

### 5. Moving a VM into another tenant crosses states

Moving a VM is a change of kind `move`, from the VM's Settings tab. It takes the VM out of its tenant's root and into the target tenant's root without recreating it.

**This replaces today's in-place "Move to tenant"** (ADR 0021 section 4, ACCESS-SEGMENTS part 3), which wrote the VM's instance file again with `network = "tenant"` in the same root. That move needed the VM's own project to have a tenant. No legacy tenant will ever have one, so the in-place path goes, with `Generated::InstanceFile::TENANT` and the `tenant_network_id` placement output it used (TENANT-MOVE).

**What can be a target.** Any ready new tenant other than the VM's own, with an address free in its /28. A legacy tenant is never a target. Moves between two new tenants work the same way as moves out of a legacy one.

**The one reviewed change.** One pull request, one commit, one approval. Its files:

- **Target root** (`tf-config/tenants/<target>/`):
  - `instance_<vm>.tf`: the VM in `modules/vm/imported`'s shape, on the target's port group, with the same name, `dns_zone` and `dns_name`;
  - `import_<vm>.tf`: two `import` blocks, for the VM (`id = "/ha-datacenter/vm/<vm>"`) and for its record (`<zone id>/<record id>`, read from the source state when the change is proposed);
  - the services file `instance_<vm>.services.yml`, moved from the source root.
- **Source root:** `instance_<vm>.tf` deleted, and `removed_<vm>.tf` with `removed { from = module.<vm>  lifecycle { destroy = false } }`.
- **Network project:** the VM's access file `access_<vm>.tf` rewritten for its new tenant: its egress becomes the target tenant's rule on the target's interface, and no longer the source tenant's. This replaces ADR 0021's separate follow-up change (`AccessRequest.follow_move!`) with a file in the same change.

**Why the imported shape.** The re-import (#102, #103) proved this path on this host: an imported VM's disk is labelled as vSphere names it ("Hard disk 1"). `modules/vm` declares `disk0` with an OVF source, so its plan would replace the disk or the VM. So a moved VM is written like the six imported VMs. The cloud-init module and token variable go, since they matter only at creation.

**The plans and the approval.** At proposal the worker plans the three roots, each with its own credentials and in a directory of its own (NFR-1, below). One fingerprint over the three binds the approval, as `Runs::CombinedPlan` does for a tenant's change 1. The plan refusals, checked at proposal, at the apply's re-plan and again at each resume:

- **Target root:** only the import of exactly `module.<vm>.vsphere_virtual_machine.vm` and `module.<vm>.cloudflare_record.this`, with the IDs in `import_<vm>.tf`; an in-place update of the VM limited to its `network_interface`; and an in-place update of the record limited to `content`. Any create, destroy or replace, or any other address, is refused.
- **Source root:** only `forget` of resources under `module.<vm>`. Any destroy, or any other change, is refused.
- **Network project:** only the VM's own access rules: rules from its egress moved from the source tenant's interface (or the legacy network's) to the target's. Anything on another interface, alias or tenant object is refused.

**The run, in order.** On approval the console merges, and the worker's `apply` run holds both VM roots' `TerraformLock` from before step 1 to after step 3:

1. **Import into the target root.** The worker re-plans all three roots from the merge commit, checks the fingerprint is the approved one (FR-S.2), then imports the two addresses into the target state with `terraform import`, the addresses and IDs read from the merged `import_<vm>.tf`. This writes state only; nothing in vSphere or Cloudflare changes. A target re-plan must then show the import blocks as no-ops and only the allowed updates.
2. **`removed { destroy = false }` in the source root.** The worker applies the source root's saved plan, which only forgets `module.<vm>`. The VM is now in the target state alone.
3. **Switch the network card.**
   - The worker applies the target root's saved plan: the VM's card moves to the target tenant's port group, in place.
   - It restarts the guest (`VirtualMachine.Interact.Reset`; by hand if refused, as today), and waits for an address in the target /28 from its Kea subnet.
   - Then a plan targeted at `module.<vm>.cloudflare_record.this` applies the record's new address, as ADR 0021 section 4's second plan did. The DNS name doesn't change (point 6).
4. **Move what goes with the VM.**
   - The network project's saved plan is applied under its own lock, with the OPNsense key alone.
   - In one transaction, the console's records keyed by tenant move to the target: the instance row, its services and backup policy (`instance_services`), its backup, service and size history (`backup_checks`, `service_checks`, `size_samples`) and its open alerts.
   - Its backups in the bucket are keyed by the VM's name (pgBackRest's `/pgbackrest/<vm>`), so nothing moves there.
   - Runs and changes keep the tenant they ran in.

The change is then applied. The run logs what may still hold the old address (`MoveRequest::HOLDERS`: fleet-cmdb's host record, SSH known_hosts, Kamal hosts and GitHub variables), and when OPNsense's host alias will have followed the record (its time to live, an hour; not waited out, ADR 0021 section 4).

**Tidy.** After step 4 the worker proposes a tidy change: `import_<vm>.tf` (target) and `removed_<vm>.tf` (source) deleted. Both roots must plan no changes, and it's approved like any change. Until it's applied, requesting or moving a VM of that name into either root is refused: a `removed` block naming an address in the configuration is an error.

**Holds and locks.**

- **The hold.** From the merge until step 4 is done, the move holds both VM roots: their `tenants` rows record the change (`held_by`). While a root is held:
  - every other change's apply on it is refused ("held by move #N: resume or finish it first");
  - no change for it can be proposed, since main already has the move's import and removed blocks, which another apply would run out of order;
  - refresh plans still run, read-only, and instance sync doesn't mark the VM removed from the source until step 4.
- **The advisory locks** (`TerraformLock`) are taken in a fixed order, source then target, so two moves in opposite directions can't deadlock. A second move on the same roots is refused at proposal by the hold anyway.
- **Terraform's state lock** stays the backstop.
- **The lock key** becomes the root's path (`terraform:tf-config/tenants/web`), not a bare name, so a new tenant and a legacy tenant of the same name never share a lock.

**Failure and resume.** The change records each finished step (`move_step`: `imported`, `forgotten`, `switched`, `addressed`, `dns`, `done`). A run that stops leaves the change failed and merged, with the step that stopped and why. **Resume** (in place of "Plan again" for a move) starts a new `apply` run that takes the locks, re-plans what's left, checks those plans against the refusals above, and goes on from the first step not done. It needs a second factor like any apply. Main can't have moved under the held roots, so no fresh approval is needed. If main changed a held root anyway (a hand-merged pull request), resume refuses and says so.

| Step | If it fails | Resume |
|---|---|---|
| 1. Import | Nothing changed in vSphere or Cloudflare. If only the VM was imported, the record isn't in the target state yet. | Imports only what `terraform state list` lacks, then checks the target plan. |
| 2. Forget | The VM is in both states. Neither root can apply (held), so neither changes it. | Re-plans the source (forget only) and applies it. |
| 3. Switch: apply | The card is either still on the source network, or moved (vSphere tells which). | Re-applies the target plan, or skips it if vSphere shows the card already on the target port group. |
| 3. Switch: restart, address | The VM is on the target port group with no address in the /28 within 15 minutes (a static address, Kea not serving, the guest not restarted). | Waits again, after the owner has looked. No rollback is automatic: after step 2 only the target root holds the VM. |
| 3. DNS | The record still holds the old address; grants by DNS name lag. | Re-runs the targeted record plan and apply alone. |
| 4. Network, records | The access rules still sit on the source interface. Records move only in the transaction, so all or none. | Re-applies the network plan, then the transaction. |

Before step 1 nothing has happened outside git: a failed first run leaves both states as they were. Main already holds the move's files, so the move can't just be closed. **Revert** proposes a change that puts both roots' files back as they were. Both its plans must show no changes, and once it's applied the holds lift. After step 1 a move can only be resumed. To undo a finished move, move the VM back if its old tenant is a new one. A VM that came from a legacy tenant can't go back; it can only move on to another tenant.

**Refused at proposal**, each with the reason in place of the button:

- the target isn't ready, is full (13 VMs, requests and moves under way counted), is the VM's own tenant, or is legacy;
- the VM isn't created yet;
- the VM, or its access file, has a change pending;
- either root is held by another move, or has a tidy change pending for this name;
- the VM is the console's own (`config/console.yml` `console_vm`): it moves by hand (CONSOLE-MOVE-RUNBOOK);
- its instance file is hand-written: convert it first, as ADR 0021 section 4 has it;
- its guest tools report a static address;
- it owns persistent volumes (ADR 0017): their disks are resources in its root, and moving them is left to a later decision;
- grants on it that the target's posture doesn't take (ADR 0021 section 2);
- it's the instance source of grants on other VMs (only possible from a legacy tenant): grant from its tenant on each and revoke these first, as today.

**Warned, not refused.** Grants from its current tenant on other VMs no longer cover it once it moves. Its current tenant loses any egress only its access file declared. And VMs it shared a legacy /24 or a tenant with stop reaching it without crossing OPNsense.

**NFR-1: each root gets only its own credentials.**

- The two VM roots get the VM integration's vSphere account, the Cloudflare token and the state bucket key. They never get the OPNsense key or `op-works-net`.
- The network project gets the OPNsense key and the state bucket key.
- Each root is planned and applied in its own environment and directory, so no root's tree holds another's saved plan, as ADR 0021 part 1 built for change 1.
- All run as the worker's one user, so main's reviewed code is still trusted not to read across them. That risk remains, as NFR-1 already says.
- The state bucket key reaches both VM roots' prefixes: one key can't be limited to one root's prefix here.

**The console's own VM still moves by hand.** It runs the worker that would apply the move, and step 3 would cut that run off. `docs/runbooks/move-console-to-tenant.md` describes ADR 0021's in-place move. It's rewritten for a cross-state move (the same files, imported and forgotten by `tf-config/bin/tf` from another machine, then the network card, restart, DNS and checks) as CONSOLE-MOVE-RUNBOOK. Until then its Settings tab keeps refusing the move with a link to the runbook, marked as being rewritten.

### 6. The DNS zone is per VM, independent of the tenant

- **Each instance file names its zone,** for example `dns_zone = "hostilecity.net"`.
- **The VM module looks it up.** `modules/vm` and `modules/vm/imported` take `dns_zone` in place of `zone_id`, and look the zone up by name with Cloudflare's `cloudflare_zone` data source (provider `~> 4.0`: `name = var.dns_zone`). The data source is skipped when `dns_record` is false (the image test boot).
- **The root variable goes.** Every root's `cloudflare_zone_id` variable goes, the four legacy roots', `network`'s and `host`'s included, and so does its value in `tf-config/shared.tfvars`. `platform/spike.tf` passes `dns_zone` too.
- **The token.** It needs Zone Read on each zone as well as DNS Edit, since the lookup lists zones. The integration check proves both, records the zones it reached, and still refuses a zone outside its list (NFR-1).
- **Request VM** offers the zones the Cloudflare token reached at its last passing check. One zone is preselected; with more than one, none is, and a request without one is refused ("Choose a DNS zone"). The record is `<name>-vm.<zone>` unless the instance sets `dns_name`.
- **The conversion** (VM-DNS-ZONE) is one pull request across every root, made by a rake task that renders each instance file with the console's own generator, so every checksum is the console's. Each file gets its root's current zone by name: the zone whose ID is `cloudflare_zone_id` today, which is hostilecity.net for all four. The module change, the variable's removal and the files land in that one commit. Each root's plan on the pull request must show no changes before it merges: the looked-up ID is the same, so the record doesn't change.
- **A move doesn't change the DNS name.** The target file keeps `dns_zone` and `dns_name`; only the record's address changes (point 5, step 3).
- **Changing a VM's zone** later isn't part of this decision. It would replace its record.

### 7. Same names allowed, through internal keys

- **A new tenant may share a legacy tenant's name.** The internal key is the plain name for a new tenant and `legacy/<name>` for a legacy one, for example `fleet` and `legacy/fleet`.
- **On screen** both show the name. A legacy one carries a "Legacy" tag wherever its name appears: lists, headers, filters, breadcrumbs, run and change titles.
- **URLs** are `/tenants/<name>` and `/tenants/legacy/<name>`. `/projects` and `/projects/<name>` redirect (301) to `/tenants` and `/tenants/legacy/<name>`: every old project was legacy.
- **Only new tenants own network objects** (`t_<name>`, `opw_t_<name>`, the VLAN and the port group), so nothing clashes in ESXi or OPNsense. The tenants file is keyed by the plain name, and holds new tenants only.

**The key migration (TENANT-RENAME)** runs once, in one transaction:

1. **Refusals.** It stops, changing nothing, if:
   - any `tenants` row exists: a VLAN row for a legacy project can't be converted, and main's tenants file is empty today, so the owner cancels or clears any first;
   - any run is queued or running;
   - two current instances share a name (point 8).
2. **Columns renamed and values rewritten.** A value in `homealert`, `fleet`, `shadetree` or `platform` becomes `legacy/<value>`. The system roots `network` and `host` stay as they are.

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
   | `tenants` | `project` | `key` | reshaped: `key`, `name`, `legacy`, `root`, `state_prefix`, `held_by`, `deleted_at`; network columns nullable; the four legacy rows inserted |

3. **The audit log isn't rewritten.** It's append-only, and the database refuses updates (FR-S.4). The migration records one audit event, "tenants.renamed", with the mapping. The audit page shows a plain legacy name in an entry from before that event as the legacy tenant.
4. **Configuration.** `config/console.yml` loses `projects:`. `console_vm` becomes `{ tenant: legacy/platform, name: console }`, and `imported_instances` is keyed by legacy keys. The boot check refuses a leftover `projects:` key.
5. **Ansible.** `ansible/inventory.py` walks `tf-config/tenants/*/` as well as `tf-config/projects/*/` (skipping `network` and `host`). Groups become `tenant_<name>` and `tenant_legacy_<name>`, and the host variable `instance_project` becomes `instance_tenant`.
6. **Reversible** while no new tenant exists.

### 8. VM names are unique across all tenants

A VM's name is its vSphere VM name, its hostname, its fleet-cmdb host and its access file's name (`access_<vm>.tf`, in the one network project). So:

- Request VM refuses a name that any current instance in any tenant has, or that any pending request or move has, and says where: "web is a VM in tenant shadetree (Legacy)", with a link. ADR 0015's fleet-cmdb host check and the DNS check still apply.
- A move keeps the name, so it never collides.
- The database backs this with a unique index on `instances.name` among current instances.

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

In **ADR 0004:** the console may also write a new tenant's `backend.tf`, `providers.tf` and `variables.tf`, and a move's `import_<vm>.tf` and `removed_<vm>.tf`, all generated with headers. It may delete an emptied legacy tenant's whole root (point 3), and never edits a hand-written file.

## Rejected

- **One shared VM root for every new tenant** (one state, a module per tenant): ADR 0010 gives each tenant its own state so a plan or a mistake in one can't reach another. A shared root would also make every tenant's apply wait on one lock.
- **Converting legacy tenants in place** (adding a VLAN to `projects/fleet` and moving its VMs inside the root, as ADR 0021 had it): the owner wants legacy space emptied, not upgraded. It would also leave four hand-written roots as tenants forever, with `projects/` paths and their own variables, beside generated ones.
- **A DNS zone per tenant:** a tenant is a network and trust boundary, not a naming one. A zone per tenant would change a VM's name when it moves, which breaks grants (by DNS name), fleet-cmdb and every client.
- **Renaming the folders and state prefixes** (`projects/fleet` to `tenants/fleet`): it moves every resource's state for a word, the risk ADR 0021 avoided, and would collide with a new tenant of the same name.
- **`terraform state mv` between pulled states** for a console move: it writes state outside an apply of a reviewed plan (ADR 0001), and a failure between the two pushes loses the VM from both states. Import and `removed` blocks put the move in the pull request, with a plan for each root.
- **The move as one apply per root, in any order:** forgetting in the source before importing in the target leaves the VM in no state, and switching the card before forgetting leaves the source root wanting it back.

## Consequences

- **The in-place move goes.** Any code or doc for it (`network = "tenant"`, `tenant_network_id`, ACCESS-SEGMENTS part 3's move) is replaced by TENANT-MOVE. The legacy /24s empty only through moves into new tenants.
- **Moved VMs lose two things.** A moved VM is in `modules/vm/imported`'s shape: its disk is changed by hand in vSphere, as for the six imported VMs, and Terraform ignores it until a later decision gives imported VMs disk changes. It also loses its cloud-init module, which only mattered at creation.
- **Two state prefixes.** The state bucket account must reach `tenants/` as well as `projects/`. The owner widens its IAM condition, and the integration's prefix becomes a list (TENANT-CREATE). Its check lists under each and is refused outside them.
- **Terraform behaviour to prove first.** TENANT-MOVE starts in a test root (as `tf-config/test-tenants/` did), proving `terraform import` beside an `import` block for the same address, a module-wide `removed` block, and the plan shapes above. If Terraform refuses the import beside its block, `import_<vm>.tf` stays in the pull request for review, and the worker imports with a plan of that file alone, before the rest.
- **A move takes the roots out of use while it runs.** From merge to step 4, nothing else applies on either VM root.
- **The console's own VM** moves only after CONSOLE-MOVE-RUNBOOK rewrites its runbook.
- **Legacy roots stay hand-written** until deleted. A legacy root can't be deleted while `spike.tf` or anything else in it has state.
- **Old links still work.** URLs, bookmarks and CLI habits using "project" keep working through `/projects` redirects. Job parameters, columns and Ansible groups change names in one release.
