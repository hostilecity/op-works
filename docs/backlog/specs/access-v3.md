# ACCESS-V3: Access tabs as inbound and outbound rule lists, one change per rule

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.2, FR-6.3, FR-6.5, FR-6.7). Decisions: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md), [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md), [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md). Mockups: [`access-v3.html`](../../mockups/console/access-v3.html), [`access-v3-add-inbound.html`](../../mockups/console/access-v3-add-inbound.html), [`access-v3-add-outbound.html`](../../mockups/console/access-v3-add-outbound.html), [`access-v3-tenant.html`](../../mockups/console/access-v3-tenant.html), [`access-v3-states.html`](../../mockups/console/access-v3-states.html).

The owner found the Access tab wordy and hard to use (2026-12-15): stacked forms, long paragraphs, and a grant that needs an approved exposure first. This replaces `instances/_access.html.erb` and `tenants/_access.html.erb` with the mockups' layout. The access file's format doesn't change.

## Scope

- **No posture strip** (owner, 2026-12-16): the mockups had one under the tabs (the posture and what it implies as chips); it was found redundant and removed from both the VM's and the tenant's Access tab. The rule lists, the built-in rows and the drawers' refusals say what the posture means.
- **Rule lists.** Inbound and Outbound, each a table of rows: port and name, source or destination, note (the grant's `reason`), status, and a row menu (Edit note, Remove). One inbound row per grant; an exposure with no grant shows one row, "Nobody yet". Built-in rows come last in their list, after the owner's rules (pending first), greyed with a lock, and have no menu:
  - inbound: the VM's own tenant (all ports), and `ssh_from_management`: 22/tcp from the whole management network, today the legacy protected /24 (`10.27.0.0/24`: console, lb, runner, image builds);
  - outbound: the baseline (DNS and time to OPNsense), and HTTP/HTTPS to the internet (`modules/tenant`'s `web` rule, sequence 8910). Today every tenant has it; under the proposed posture only public does, and until that lands a protected or private tenant's row says "Removed for protected by the proposed posture".
- **Status.** Active (on main and applied), Pending with the change's link (in an open change), Removing with the change's link (struck through), and the warnings below. A pending-change bar above the lists names the open change and links to Review.
- **Add inbound rule.** A drawer (full screen on a phone):
  1. Port: presets HTTPS 443/tcp, SSH 22/tcp, Postgres 5432/tcp, Custom; name, ports and protocol stay editable. A port the VM already exposes is reused by name.
  2. Source: grouped radio rows (tenants, VMs on a legacy /24, legacy /24s, internet), filtered by a search box. Only sources the posture takes can be picked; the others stay listed, disabled, with one line saying why (same tenant, posture, never the internet). A tenant is always the whole tenant.
  3. Note, optional.
  4. What changes: the operations in words, with the access file and whether it's a new change or joins the open one.
  The submit opens one change holding both operations: `expose` (if the port isn't exposed) and `grant`. A new `AccessRequest` operation, `add_inbound`, validates both together, so a refused grant leaves no exposure in the change.
- **Add outbound rule.** The same drawer: destination is an OPNsense alias (synced list, with the ports each is already allowed on) or "A VM's exposed port", which writes the grant into that VM's access file, as its inbound list then shows. Port presets HTTPS 443, SMTP 587, SSH 22, Custom. It says the rule applies to every VM in the tenant.
- **Tenant Access tab.** The same lists for all the tenant's VMs, each inbound row naming its VM, and Add inbound rule asks for the VM first. "Into other tenants" lists the grants this tenant holds to other tenants' VMs.
- **Empty states.** "No inbound rules" with quick buttons (Allow HTTPS 443, SSH 22, Postgres 5432, Custom rule), each opening the drawer filled in; "No outbound rules" with Add outbound rule.
- **Warnings, inline, one line each with the fix:**
  - a retired source: "Remove this rule";
  - a source on the VM's own legacy /24: "Not enforced";
  - an alias missing at the last sync: "Alias missing", with Remove.
- **One open change per VM.** Today a second change is refused while one is open. Proposed: a new rule or removal joins the open change (a new commit on its branch, re-planned) until it's approved; the drawer and its button say so ("Add to change #71"). If the owner keeps the refusal, the Add buttons are disabled with "Change #71 is open: approve or close it first."
- **Posture rules (owner, 2026-12-15, proposed, not yet in an ADR):** public takes any tenant, the legacy /24s and the internet, and has HTTP/HTTPS egress built in; protected takes any tenant and the legacy /24s, never the internet; private takes only protected tenants, never public ones, the internet or (as drawn) the legacy /24s; protected and private have no egress but rules. lb (cloudflared) and the GitHub runner each go in their own public tenant (same date, proposed; this supersedes ADR 0021's protected `ci` idea). The ADR amends ADR 0021 section 2, where private takes nothing from other tenants, and updates FR-6.3, FR-6.6 and FR-6.7. `AccessRequest::ACCEPTED`, the generated access file, `modules/access` and `modules/tenant` (the `web` rule, 8910, made posture-dependent) change together, in a pull request that records the ADR. Until then the UI shows today's behaviour.

## Delivery

In two pull requests:

1. **The screens** (part 1): rule lists, drawers, warnings and empty states as the mockups have them; `add_inbound` (expose and grant in one change), `remove_inbound` (revoke, and stop exposing the port once nobody may reach it) and `note`; and a new operation joining the file's change while it waits for approval: the propose run pushes the new file as a commit on the change's branch (refusing a branch moved since its plan), renames its pull request and plans the head again. "Add outbound rule" also takes another VM's exposed port, a grant in that VM's file. The posture behaviour is today's: the built-in rows and accepted sources are what `AccessRequest::ACCEPTED`, `modules/access` and `modules/tenant` (8910 web for every tenant) do now, said in one place, `AccessPosture`. The built-in SSH and baseline rows read `tenant_management` and `tenant_baseline` as the network project's last plan took them (`NetworkSetting`, recorded by the worker, since the web app has no checkout); until a plan has recorded them, the SSH row says "not read yet".
   A tenant's outbound rules are kept in one VM's access file: the one that holds some already, else the first by name (`AccessRules#egress_holder`), so they stay in one file as VMs come and go; the drawer and the list say which. Retiring or moving that VM takes them with it, as its Retire and Move confirmations say. A join that pushes nothing (refused before the push) puts the change back as it was, waiting for approval, saying why; after the push, the change keeps the pushed head. The network settings are recorded only from plans of main's head (Plan, Plan again of a merged change, the apply's plan of the merged commit), never from a pull request's head.
2. **The posture** (part 2): the ADR amending ADR 0021 section 2, the requirements, posture-dependent egress (8910 web for public only) and private taking protected tenants, changing `AccessPosture`, `AccessRequest::ACCEPTED`, the access file's check, `modules/access` and `modules/tenant` together. The better home for a tenant's outbound rules is a file of the tenant's own (`access_tenant_<name>.tf`), not one of its VMs' files: retiring or moving a VM would then never take them along.

## Out of scope

- Creating or editing OPNsense aliases (never, ADR 0016).
- Changing the access file's format.
