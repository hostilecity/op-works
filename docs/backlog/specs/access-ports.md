# ACCESS-PORTS: VMs expose ports, tenants own the inbound rules

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.2, FR-6.3, FR-6.5, FR-6.7). Decisions: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md), [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md), [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), ADR 0024 (tenant postures, in PR #279). Mockups: [`access-v4-vm.html`](../../mockups/console/access-v4-vm.html), [`access-v4-expose.html`](../../mockups/console/access-v4-expose.html), [`access-v4-vm-states.html`](../../mockups/console/access-v4-vm-states.html), [`access-v4-tenant.html`](../../mockups/console/access-v4-tenant.html), [`access-v4-add-inbound.html`](../../mockups/console/access-v4-add-inbound.html), [`access-v4-edit-rule.html`](../../mockups/console/access-v4-edit-rule.html), [`access-v4-tenant-states.html`](../../mockups/console/access-v4-tenant-states.html).

The owner's model (2026-12-16), to make network rules understandable at a glance:

- A VM only **exposes ports**: named port sets (https 443/tcp, ssh 22/tcp, postgres 5432/tcp). Exposing is console-only, saved at once, with no pull request, and adds no firewall rule by itself.
- **Inbound rules live on the tenant's Access tab.** A rule is a source (another tenant, a legacy /24, a legacy VM, or the internet for a public tenant only, as ADR 0024 has it) and one or more targets. A target is either a VM's exposed port (fixed), or a port name across the tenant ("https on every VM in shadetree that exposes it"), which follows VMs that expose it later. An internet source takes fixed targets only, each with its own WAN port (below). A rule's targets can be edited. Only rules change the firewall, so adding, editing or removing one opens a change, or joins the open one.
- **Outbound rules** stay on the tenant's Access tab, tenant-wide: OPNsense aliases (shown with an "alias" tag) or another VM's exposed port.
- **Legacy tenants and VMs** get a read-only minimum; they are all to be replaced.
- **The VM page** answers "who can reach this VM?" read-only, in a Network card on its Overview: each exposed port and which tenant rules let whom in, linking to the tenant's Access tab, and where its outbound comes from. VMs have no Access tab.

## Data model (proposed)

**Option A (drawn): exposures move into the console's database.** An exposure on its own changes nothing in OPNsense, but it is desired configuration that git could hold, so this needs an ADR 0001 amendment (below):

- `tenant_ports`: a port name in a tenant (`tenant_id`, `name`, `ports`, `protocol`). A name means the same ports in the whole tenant, so "https on every VM" is one thing; the Expose dialog fixes the ports once the tenant has the name. A row goes when no VM exposes it and no rule names it.
- `port_exposures`: a VM exposing a tenant port (`instance_id`, `tenant_port_id`, `state`: `exposed`, `exposing` or `removing`, and `change_request_id` while a change carries it). `exposing` and `removing` exist only when a rule uses the name (below); otherwise the row is written or deleted at once, and audited (`exposure.added`, `exposure.removed`).

**Rules are generated Terraform, as today (ADR 0016).** One generated file per tenant, `tf-config/projects/network/access_tenant_<name>.tf`, with the generated header and checksum, written only through a change. It replaces the per-VM `access_<vm>.tf` files of VMs in tenants, and also takes the tenant's outbound rules (the home ADR 0024 asked for, so `AccessRules#egress_holder` goes). For each rule it holds:

- `id`, `source` (kind and name, with its alias or /24 as today), `reason`;
- `targets`: each either `{ vm, port }` (fixed) or `{ port, every = true }` (a port name);
- `expands_to`: for a port-name target, the VMs exposing that name when the file was written, each with its host alias, ports and protocol.

The console reads rules from main and from open changes, as today. The exposures a rule targets are copied into the file (host alias, ports), so the file stands alone and the plan shows exactly what opens; an exposure no rule targets is in the database only.

**`modules/access` is reworked, not extended.** Today it is per instance: one host alias for the VM, a port alias per exposure, a source alias per instance grant, one filter (or port forward plus filter) per grant keyed by the grant's id, and no nested aliases. The tenant file calls a reworked module (or a new `modules/tenant_access`) that takes rules and their targets:

- **Fixed targets:** one filter per target, keyed by a stable target id (`<rule id>-<target id>`, ids generated once like today's `g1a2b3c` and kept on edits), from the source to the VM's host alias on the tenant port's ports alias. Adding or removing a target creates or destroys only its own filter.
- **Port-name targets:** expanded at file-generation time to the VMs exposing the name then, never at plan time. Each becomes one host alias group per port-name target (`opw_tp_<tenant>_<name>_<hash>`, whose content is the expanded VMs' host aliases: a nested alias) and one filter per rule and port name, from the source to that group on the port's alias. A VM joining or leaving the name changes only the group's content, an in-place update: still a plan, still a change.
- **No VM now.** A port name no VM exposes leaves the group empty. It must be checked that `browningluke/opnsense` 0.26.0 and OPNsense accept an empty host alias and that a filter on it matches nothing. If not, the generator leaves out that rule's filter and group while the expansion is empty (the rule stays in the file, with an empty `expands_to`), so the first VM to expose the name creates them in its change.
- **Internet sources** stay a port forward plus a pass filter per target (today's `internet_grants`). A forward reaches exactly one host and one WAN port, so an internet rule takes fixed targets only, each with its own WAN port, unique on the WAN interface; the drawer greys out the port-name group for the internet (mockup `access-v4-tenant-states.html`), and the generated file's check refuses one.

**Option B: exposures stay in git.** The tenant's ports and exposures go in the tenant file (or a per-tenant `ports_<tenant>.auto.tfvars`), and "console-only" means "no firewall change, no approval": an exposure no rule uses is committed straight to main by the worker, with an empty plan, instead of through a change request. Git keeps the whole desired configuration and ADR 0001 holds as written; the cost is a commit and a plan run for every expose and remove, and a worker that pushes to main without approval only when the regenerated Terraform is unchanged. The owner chooses A or B.

Rejected: a port-name target as one rule to the tenant's /28 on the port. It needs no expansion, but every VM in the tenant would take the port whether it exposes it or not, and exposing would mean nothing.

**One rule per source in a tenant (proposed).** Adding from a source that has a rule opens that rule's Edit, so each source appears once and a row answers "what can this source reach here?". If the owner prefers several rules per source (each with its own note), the picker drops the "has a rule" lines.

## When exposing changes the firewall (design point 1, for the owner)

Exposing is console-only only while no rule uses the port's name. A port-name rule ("fleet → metrics on every VM") makes an exposure a firewall change, and saving it at once would bypass review. Proposed:

| Action on a VM | A rule uses the name? | What happens |
|---|---|---|
| Expose a port | No | Saved at once, audited, no change. |
| Expose a port | Yes, a port-name rule | The dialog says which rules ("metrics is used by 1 inbound rule: Tenant fleet") and opens a change (or joins the tenant file's open one) regenerating the file with the VM in the rule's expansion. The exposure is `exposing`, shown pending, until applied; closing the change unmerged deletes it. |
| Remove an exposure | No | Removed at once. |
| Remove an exposure | Yes, as a fixed target or through a port name | A change removes the VM's port from every rule that uses it; the exposure is `removing` until applied, then deleted. |
| Remove an exposure | It is a rule's last target | Design point 2 below. |
| Expose or remove a port | A rule in an open change (not yet on main) uses it | The same as a rule on main: "a rule uses the name" reads main and every open change of the tenant file. The exposure joins that change, which is regenerated and planned again. |
| Any exposure added or removed | A change of the tenant file is open | The open change is regenerated, so its `expands_to` match the exposures; an exposure no rule uses changes nothing in it and stays console-only. |
| Change a tenant port's ports, or rename it | A rule uses it (main or an open change) | Refused, saying which rules: remove the name from those rules first. Changing a name no rule uses is saved at once. |
| Request a VM into a tenant with exposures in its request | A rule uses one of the names | The request's change also regenerates the tenant file with the new VM in the expansions, and its card lists the rules that will reach it. |

**Drift check.** The worker compares the database's exposures with main's `expands_to` on each plan of the network project. A difference (an exposure saved while a change was in flight, a failed write) shows on the tenant's Access tab and the VM's Network card with "Regenerate", which opens a change.

Alternatives the owner may prefer: (a) refuse to expose a covered name on the VM page and send the owner to the tenant's tab to add the VM there; (b) let port-name rules follow exposures without review, accepting that a console-only action opens the firewall (rejected here: against ADR 0001's review of every infrastructure change).

## Removing a rule's last target (design point 2, for the owner)

A rule needs at least one target. Removing an exposure that is the only target of a fixed rule (or unticking every target in Edit) says so in red and offers one change that removes both the exposure and the rule ("Remove port and rule"), with "Keep the port" and a link to edit the rule to point elsewhere first. A port-name target that covers no VM now is not empty: the rule stays and waits for a VM to expose the name.

## Screens

As the mockups show:

- **VM page, Network card** (Overview): exposed ports, each with the sources that reach it (icon, name, which rule) linking to the tenant's Access tab; "Nobody outside the tenant" for a port no rule uses; one line for the built-ins (the same tenant, SSH from management); one line naming the tenant's outbound rules. Expose port and each row's Remove open a dialog whose outcome box says, before saving, whether it is saved at once or opens or joins a change. Pending exposures are marked with their change.
- **Expose dialog:** presets HTTPS 443/tcp, SSH 22/tcp, Postgres 5432/tcp, Custom; a preset the VM exposes is disabled and tagged; a name the tenant has fixes its ports. Custom refuses a preset's name with other ports ("https" on 8443 must be named otherwise, such as `https-alt`), so a preset's name always means its port in every tenant.
- **Tenant Access tab:** Inbound rules as rows reading source → targets, every target with its port; a port-name target marked "on every VM" with the VMs it covers now; Note, Status (Active, Pending, Editing, Removing with the change's link, "No VM now", "Source gone" with Remove this rule), row menu (Edit, Edit note, Remove). Built-in rows (same tenant; SSH from management) last and greyed. Outbound rules as ACCESS-V3, alias rows with an "alias" tag only, a VM-port destination linking to the other tenant's rule. No posture strip, no built-in blocked rows.
- **Add inbound rule drawer:** source picker (tenants, VMs on a legacy /24, networks, internet; refused ones say why); for the internet (a public tenant only) the port-name group is greyed out and each fixed target takes a WAN port; otherwise targets in two groups, port names (with the VMs each covers now) and single VM ports (greyed when a ticked name covers them); note; what changes, saying whether it opens a change or joins one.
- **Edit rule drawer:** the source fixed; the same target lists with current targets ticked and new ones marked; Remove rule.
- **Empty states:** no rules (quick "Allow into <port>" buttons per exposed name), no exposed port in the tenant (Add inbound rule disabled, pointing to the VMs).
- **Legacy tenant and VM:** read-only. A legacy tenant's tab lists its VMs' access-file rules without menus; a legacy VM's Network card lists its exposures and the tenant rules it is a source in. Retiring a legacy VM still removes its file (ADR 0016); nothing else is offered.

## Changes and pending

- One open change per tenant access file. A new rule, an edit, a removal, or an exposure that a rule uses joins it while it waits for approval (ACCESS-V3's join: a new commit on its branch, planned again); its button says "Add to change #N".
- The tab and the Network card show a pending bar per open change; rows and exposures in it are marked with its number.

## Migration from today's per-VM grants

One change per tenant (`access_migrate`), after ACCESS-V3 part 2:

1. For each VM in the tenant, its `access_<vm>.tf` exposures become `tenant_ports` and `port_exposures` rows (conflicting ports under one name stop the migration with the names to rename first).
2. Its grants become tenant rules, one per source, each target fixed (`{ vm, port }`): no port-name target is made for the owner. Its egress becomes the tenant's outbound rules, de-duplicated.
3. The change writes `access_tenant_<name>.tf`, removes the VMs' `access_<vm>.tf`, and adds `moved` blocks from the old module addresses to the new ones. Descriptions name the tenant now, and per-VM port aliases become tenant-port aliases, so the plan can't be moves only: it must be **moves and in-place updates only, with no create or destroy of any filter, NAT or alias resource**. To get there, each migrated target keeps its grant's id as its key (a source's grants grouped into one rule keep one filter per old grant, not one merged filter), the port alias of each exposure moves to its tenant port, and two VMs exposing one name with the same ports share one tenant-port alias only after a later change (the migration keeps one per VM). The migration's check reads the plan's resource actions (`terraform show -json`) and refuses anything but `no-op`, `update` and moves; the owner approves it like any change.
4. Grants on other tenants' VMs whose source is this tenant migrate with the target's tenant.

Legacy VMs' files stay as they are.

## Retiring and moving a VM

- **Retire:** the retire change also regenerates the tenant file: the VM leaves every fixed target and every port-name expansion; a rule left with no fixed target and no port-name target is removed, listed on the Retire card. Its exposure rows are deleted when the change is applied. A legacy VM that is a rule's source shows "Source gone" with Remove this rule, as today.
- **Move to another tenant:** the Move card lists what changes in both tenants: the rules in the old tenant that lose the VM (removed if left empty), and the port-name rules in the new tenant that will cover it because of its exposures. Both files change in the move's change. Its exposures go with it, refused if the new tenant has the same name with other ports (rename first). A legacy VM moving in turns its access file into exposures and fixed rules in the new tenant's file, as the migration does.

## ADR amendments (owner decides)

- **ADR 0016, Decision, "Generated files":** one generated file per tenant (`access_tenant_<name>.tf`) instead of per exposing instance; exposures are console records, in the file only when a rule targets them. **Consequences:** "a VM's page can list what it exposes and who may reach it" now reads tenant rules; "a retired VM's exposures and grants must be removed in the same change" becomes the retire rule above.
- **ADR 0021, section 3:** a target is a VM's exposure or a port name across the tenant, expanded when the file is written; egress no longer sits in a VM's access file ("As built" there and ADR 0024's consequence); the grant's source being a tenant is unchanged.
- **ADR 0001, a new exception (owner decision, option A only):** ADR 0001's database holds only what git can't (observed state, runs, approvals, audit). Exposures are desired configuration git could hold, so keeping them only in the database is an exception, recorded like ADR 0023's `state rm` one: working without the console (reading git, running Terraform by hand) no longer shows which ports a VM exposes beyond those a rule targets. Their recovery path is the console database's backup and restore (the console VM's runbook); after a restore, the drift check above compares them with main's `expands_to`. Option B needs no exception.
- **ADR 0004:** it lets the console write only `instance_*` files (and the later named exceptions). It gains `access_tenant_<name>.tf` as a generated kind, and the console deleting `access_<vm>.tf` files in the migration and on later moves, replacing ADR 0016's one generated file per exposing instance.
- `requirements.md`: FR-6.2 and FR-6.3 say exposures and grants per VM; they change to exposures per VM and rules per tenant.

## Decisions for the owner

1. Design point 1: exposing or removing a port that a rule uses opens (or joins) a change, as proposed, or one of the alternatives.
2. Design point 2: removing a rule's last fixed target removes the rule in the same change.
3. One rule per source in a tenant.
4. Option A (exposures in the console's database, with an ADR 0001 exception, restored from the database backup) or option B (exposures in git, committed without approval when no rule uses them); and the tenant access file.
5. A port name fixes its ports across the tenant; changing or renaming one a rule uses is refused.
6. Legacy tenants and VMs read-only.
7. An internet source takes fixed targets only, each with its own WAN port.

## Out of scope

- Creating or editing OPNsense aliases (never, ADR 0016).
- A per-VM matrix view: the Network card answers per-VM questions; a matrix can come later if the rule list grows.
