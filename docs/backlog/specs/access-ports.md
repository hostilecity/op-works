# ACCESS-PORTS: VMs expose ports, tenants own the inbound rules

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.2, FR-6.3, FR-6.5, FR-6.7). Decisions: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md), [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md), [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), ADR 0024 (tenant postures, in PR #279). Mockups: [`access-v4-vm.html`](../../mockups/console/access-v4-vm.html), [`access-v4-expose.html`](../../mockups/console/access-v4-expose.html), [`access-v4-vm-states.html`](../../mockups/console/access-v4-vm-states.html), [`access-v4-tenant.html`](../../mockups/console/access-v4-tenant.html), [`access-v4-add-inbound.html`](../../mockups/console/access-v4-add-inbound.html), [`access-v4-edit-rule.html`](../../mockups/console/access-v4-edit-rule.html), [`access-v4-tenant-states.html`](../../mockups/console/access-v4-tenant-states.html).

The owner's model (2026-12-16), to make network rules understandable at a glance, revised the same day ("you're doing too much here"):

- A VM only **exposes ports**: named ports (https 443/tcp, ssh 22/tcp, or a custom one). Exposing is saved at once, with no approval, and never changes the firewall; what saving means depends on where exposures live (options A and B below).
- **No implicit rules.** A rule reaches only the VM ports picked for it. Exposing a port never adds it to a rule.
- **Inbound rules live on the tenant's Access tab.** A rule is a source (another tenant, a legacy /24, a legacy VM, or the internet for a public tenant only, as ADR 0024 has it) and one or more targets, each an exposed port on one VM. Only rules change the firewall, so adding, editing or removing one opens a change, or joins the open one.
- **Outbound rules** stay on the tenant's Access tab, tenant-wide: OPNsense aliases (shown with an "alias" tag) or another VM's exposed port.
- **Legacy tenants and VMs** are read-only; they are all to be replaced.
- **The VM page** has a Network card on its Overview: each exposed port and the sources that reach it. VMs have no Access tab.

## Data model (proposed)

**Option A (chosen by the owner, 2026-12-16): exposures live in the console's database.** `port_exposures`: `instance_id`, `name`, `ports`, `protocol`; a name is unique on its VM. Rows are written or deleted at once and audited (`exposure.added`, `exposure.removed`). This needs a new ADR 0001 exception (below).

**Option B (not chosen): exposures stay in git.** A VM's exposures go in a per-tenant `ports_<tenant>.auto.tfvars`. For each expose or remove, the worker opens a pull request and merges it automatically when its plan is empty (no firewall change), without an approval. Git keeps the whole desired configuration; the cost is a pull request and a plan run for every expose and remove, and an auto-merge without approval, which ADR 0001 does not allow today.

**Both options need an ADR 0001 exception** (below): A for desired state kept only in the database, B for pull requests merged without an approval. The owner chooses A or B.

**Rules are generated Terraform, as today (ADR 0016).** One generated file per tenant, `tf-config/projects/network/access_tenant_<name>.tf`, with the generated header and checksum, written only through a change. It replaces the per-VM `access_<vm>.tf` files of VMs in tenants, and also takes the tenant's outbound rules (the home ADR 0024 asked for, so `AccessRules#egress_holder` goes). For each rule it holds `id`, `source` (kind and name, with its alias or /24 as today), `reason`, and `targets`, each `{ id, vm, port }` with the VM's host alias and the port's ports and protocol copied in, so the file stands alone. An exposure no rule targets is not in the file.

**`modules/access` is reworked, not extended.** Today it is per instance (a host alias, a port alias per exposure, one filter per grant keyed by the grant's id). The tenant file calls a reworked module (or a new `modules/tenant_access`) that takes rules and their targets: one filter per target, from the source to the VM's host alias on the port's alias, keyed by a stable target id (`<rule id>-<target id>`, generated once like today's `g1a2b3c` and kept on edits). Adding or removing a target creates or destroys only its own filter. An internet source stays a port forward plus a pass filter per target (today's `internet_grants`), each target with its own WAN port, unique on the WAN interface.

**One rule per source in a tenant (proposed).** Adding from a source that has a rule opens that rule's Edit, so each source appears once. If the owner prefers several rules per source (each with its own note), the picker drops the "has a rule" lines.

## Exposing and removing ports

| Action on a VM | What happens |
|---|---|
| Expose a port | Saved at once, audited, no firewall change. Option A: a database row, no pull request. Option B: a pull request the worker merges at once (empty plan). |
| Remove a port no rule targets | Removed at once, audited, the same way. |
| Remove a port a rule targets (on main or in an open change) | Refused in one line naming the rule, linked: "lb's rule uses this port. Remove it from the rule first." |
| Change the ports of an exposure a rule targets | Refused the same way. |

## Removing a rule's last target (for the owner)

A rule needs at least one target. In Edit rule, unticking every target turns Save into Remove rule, which removes the rule in one change.

## Screens

As the mockups show:

- **VM page, Network card** (Overview): Expose port, and a table of exposed ports, each with the names of the sources that reach it (linking to the tenant's Access tab), or "Nobody outside <tenant>". Each row's menu has Remove.
- **Expose dialog:** presets HTTPS 443/tcp, SSH 22/tcp and Custom; a preset the VM exposes is disabled and tagged. Name, Ports and Protocol show only for Custom; a preset has its own (owner, 2026-12-29). Saving exposes at once.
- **Tenant Access tab:** inbound rules as rows reading source → targets, each target a VM and port; Note, Status (Active, Pending, Editing, Removing with the change's link, Source gone with Remove this rule), row menu (Edit, Edit note, Remove). Built-in rows (same tenant; SSH from management) last and greyed. Outbound rules as ACCESS-V3, alias rows with an "alias" tag only.
- **Add inbound rule drawer:** source picker (tenants, VMs on a legacy /24, networks, internet; refused ones say why); targets as one list of exposed VM ports; for the internet (a public tenant only) each target takes a WAN port; note; what changes.
- **Edit rule drawer:** the source fixed; the same target list with current targets ticked and new ones marked; Remove rule.
- **Empty states:** no rules; no exposed port in the tenant (Add inbound rule disabled, pointing to the VMs).
- **Legacy tenant and VM:** read-only. Retiring a legacy VM still removes its file (ADR 0016).

## Changes and pending

- One open change per tenant access file. A new rule, an edit or a removal joins it while it waits for approval (ACCESS-V3's join: a new commit on its branch, planned again); its button says "Add to change #N". Since 2026-12-23 (owner) it joins one that is being prepared too: the run in progress takes every rule that joins, in one more plan for all of them, and puts none up for approval that lacks one. A failure keeps the rules, for **Try again** or for the next rule to go on from.
- The tab shows a pending bar per open change; rows in it are marked with its number.

## Migration from today's per-VM grants

One change per tenant (`access_migrate`), after ACCESS-V3 part 2:

1. For each VM in the tenant, its `access_<vm>.tf` exposures become exposures (option A: `port_exposures` rows; option B: the tenant's tfvars).
2. Its grants become tenant rules, one per source, each target a VM's port. Its egress becomes the tenant's outbound rules, de-duplicated.
3. The change writes `access_tenant_<name>.tf`, removes the VMs' `access_<vm>.tf`, and adds `moved` blocks from the old module addresses to the new ones. Descriptions name the tenant now, so the plan can't be moves only: it must be **moves and in-place updates only, with no create or destroy of any filter, NAT or alias resource**. To get there, each migrated target keeps its grant's id as its key (a source's grants grouped into one rule keep one filter per old grant), and each exposure keeps its port alias. The migration's check reads the plan's resource actions (`terraform show -json`) and refuses anything but `no-op`, `update` and moves; the owner approves it like any change.
4. Grants on other tenants' VMs whose source is this tenant migrate with the target's tenant.

Legacy VMs' files stay as they are.

## Retiring and moving a VM

- **Retire:** the retire change also regenerates the tenant file: the VM leaves every rule's targets, and a rule left with no target is removed, listed on the Retire card. Its exposures are deleted when the change is applied. A legacy VM that is a rule's source shows "Source gone" with Remove this rule, as today.
- **Move to another tenant:** the Move card lists the rules in the old tenant that lose the VM (removed if left empty). Its exposures go with it; no rule in the new tenant reaches it until one is added. A legacy VM moving in turns its access file into exposures and rules in the new tenant's file, as the migration does.

## ADR amendments (owner decides)

- **ADR 0016, Decision, "Generated files":** one generated file per tenant (`access_tenant_<name>.tf`) instead of per exposing instance; exposures are in the file only when a rule targets them. **Consequences:** "a VM's page can list what it exposes and who may reach it" now reads tenant rules; "a retired VM's exposures and grants must be removed in the same change" becomes the retire rule above.
- **ADR 0021, section 3:** a target is one VM's exposed port, picked explicitly; egress no longer sits in a VM's access file ("As built" there and ADR 0024's consequence); the grant's source being a tenant is unchanged.
- **ADR 0001, a new exception (either option):** ADR 0001 has the console change infrastructure only through a pull request, and its database hold only what git can't (observed state, runs, approvals, audit). **Option A:** exposures are desired configuration git could hold, so keeping them only in the database is an exception, recorded like ADR 0023's `state rm` one: working without the console no longer shows which ports a VM exposes beyond those a rule targets. Their recovery path is the console database's backup and restore (the console VM's runbook). **Option B:** the worker merges an exposure's pull request without an approval when its plan is empty; the exception is that auto-merge, limited to `ports_<tenant>.auto.tfvars` and to an empty plan.
- **ADR 0004:** it lets the console write only `instance_*` files (and the later named exceptions). It gains `access_tenant_<name>.tf` as a generated kind (and `ports_<tenant>.auto.tfvars` under option B), and the console deleting `access_<vm>.tf` files in the migration and on later moves, replacing ADR 0016's one generated file per exposing instance.
- `requirements.md`: FR-6.2 and FR-6.3 say exposures and grants per VM; they change to exposures per VM and rules per tenant.

## Decisions

Owner, 2026-12-16:
- Option A: exposures in the console's database, with an ADR 0001 exception for database-only state, restored from the database backup; and the per-tenant access file.
- Inbound rules target explicit VM ports only (1:1); no tenant-wide port-name targets. An opt-in "also add this VM to sibling rules" shortcut may be revisited later.
- The built-in rows (same tenant; SSH from management) stay shown on the tenant tab for now.

- Removing a rule's last target removes the rule in the same change: unticking every target in Edit turns Save into Remove rule.
- One rule per source in a tenant: picking a source that has a rule opens its Edit.
- Legacy tenants and VMs are read-only.
- An internet rule's targets each take their own WAN port.
- Exposing or removing a port is console-only and saved at once, never a change; removing a port a rule uses is refused in a short line linking the rules.
- Expose's presets are HTTPS, SSH and Custom only. The VM page has no Access tab, only the Network card (no subtext, no outbound summary). Outbound rules stay tenant-level, alias rows showing only an "alias" tag.
- The migration plans only moves and in-place updates (no create or destroy of a filter, NAT rule or alias), keyed by the old grant ids.

## As built

Part 1 (data model, file and migration):

- `port_exposures` (`PortExposure`, `ExposeRequest`); a VM on a legacy /24, or a retired one, is refused.
- `Generated::TenantAccessFile` writes `access_tenant_<name>.tf`, calling the new `modules/tenant_access` (legacy VMs keep `modules/access`). A target's id keys its filter: `t1a2b3c` for a new one, the grant's `g1a2b3c` for a migrated one, unique in the file (not `<rule id>-<target id>`, so a migrated filter keeps its old key). A migration's file declares every port alias and host alias the old files had, so nothing is destroyed; the next write of the file drops the ports no rule targets, and the moved blocks. `tf-config/test-tenant-access/example/` is the generator's output, checked by Infra CI's fmt and validate.
- `TenantAccessRequest`: add_rule, edit_rule (none ticked removes it), remove_rule, allow_from (another tenant's outbound rule to one of this tenant's ports), note, egress, unegress; each opens a change of the tenant's file or joins its open one.
- `AccessMigration` (kind `access_migrate`): one change per tenant; the plan check refuses anything but moves and `update`. Egress is kept per id, not de-duplicated: dropping a duplicate would destroy its filter, which the migration may not do; a duplicate can be removed by a later change.
- A retire takes the VM out of its tenant's rules in a change beside the retire; its exposures go when the retire is applied. A move of a VM that a rule targets is refused until it's taken out of the rules (the Move card's automatic removal is a later step), and a VM with its own access file isn't moved into a tenant whose rules are in its file.

Part 2 (the screens):

- The VM page has no Access tab. Its Overview's Network card (`NetworkCard`) lists each exposed port and the sources whose rules reach it (main and an open change), each linking to the rule on the tenant's Access tab, or "Nobody outside <tenant>". Expose port is a dialog (HTTPS, SSH, Custom; a preset the VM exposes is off and tagged); each row's Remove is a dialog: "Stop exposing …?" at once, or the refusal naming each rule, linked to its Edit. A VM on a legacy /24 shows its own file's ports, read-only.
- The tenant's Access tab (`TenantRules`): inbound rows read source → targets, statuses Active, Pending, Editing (targets marked + and −), Removing and Source gone (with Remove this rule); built-in rows last. Outbound: the tenant's aliases (an "alias" tag) and the VM ports it reaches in other tenants (that tenant's rule, linked). Drawers: Add inbound rule (a source that has a rule links to its Edit; targets are the tenant's exposed ports; from the internet each takes a WAN port), Edit rule (unticking every target turns Save into Remove rule), Remove rule's dialog, Edit note, Add outbound rule. Empty states: no exposed port (Add inbound rule off, linking the VMs) and no rules.
- A tenant whose VMs still have their own files shows their rules as the migration would write them, read-only, with Move into <tenant>'s file. A legacy tenant shows its VMs' files the same way, read-only; it no longer lists what its VMs reach in other tenants.
- The per-VM Access UI (`AccessRequest`, `AccessRules`, its drawers) is gone: legacy VMs are read-only, and a retire still deletes a legacy VM's file. The Retire card lists the rules a retire takes the VM out of.

## Out of scope

- Creating or editing OPNsense aliases (never, ADR 0016).
- A per-VM matrix view: the Network card answers per-VM questions; a matrix can come later if the rule list grows.
