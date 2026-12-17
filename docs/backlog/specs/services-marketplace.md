# SERVICES-MARKETPLACE: a VM's Services tab as a marketplace, with a tab per installed service

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.2). Decisions: [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md), [ADR 0018](../../decisions/0018-database-backups.md). Mockups: [`services-v3-marketplace.html`](../../mockups/console/services-v3-marketplace.html), [`services-v3-empty.html`](../../mockups/console/services-v3-empty.html), [`services-v3-install.html`](../../mockups/console/services-v3-install.html), [`services-v3-remove.html`](../../mockups/console/services-v3-remove.html), [`services-v3-scale.html`](../../mockups/console/services-v3-scale.html), [`services-v3-request.html`](../../mockups/console/services-v3-request.html).

The owner's request (2026-12-16): a VM's services shown like an app marketplace, where the owner opts the VM into Docker, Postgres, a GitHub Actions runner and, later, more; backups become part of PostgreSQL; each installed service gets its own tab. The per-service tabs are [SERVICE-TABS-DOCKER](service-tabs-docker.md), [SERVICE-TABS-POSTGRES](service-tabs-postgres.md) and [SERVICE-TABS-RUNNER](service-tabs-runner.md).

## Scope

- **Tabs.** Overview, Services, one tab per installed service that has one (Docker, PostgreSQL, GitHub runner), Settings. There is no Backups tab (its contents move to PostgreSQL) and no Access tab (ACCESS-PORTS, PR #284). A service tab appears when the service is on main *and* applied (the latest `service_apply` for it succeeded), so a pending install shows no empty tab. `?tab=backups` redirects to `?tab=postgres#backups`; the health rail's Backups signal links there too (since owner, 2026-12-17, the Services signal does, when backups need attention: there is no Backups signal).
- **Cards.** One per catalog entry: icon, title, category, the catalog's one-line description, what it needs (`depends_on`), and a state, nothing else (owner, 2026-12-16: no inputs, versions or live figures on a card; those are in the install dialog and the service's tab). States: Installed (with "In step" or the check's state, and Open tab), Available (Install), Installing or Removing (the change's link), Install failed (the failing task's name and the fix), or Not offered (with the reason, such as the fleet agent on an image family with no agent release). The fleet agent is an ordinary service here ([FLEET-AGENT-SERVICE](fleet-agent-service.md)); it has no tab, so its installed card links to fleet-cmdb and carries Remove.
- **Groups and finding.** Installed first, then Available. A search box (name, description, category), an All / Installed / Available filter and category chips with counts; categories with no services are hidden. Nothing needs it with four services; it is there so more roles add cards, not layout. Past about eight categories the chips become a select on a phone.
- **Install** opens a dialog with only: the dependency line (what is added with it; Docker is added in the same change and installed first), the service's settings (the catalog's inputs as today's form, and for PostgreSQL the backup method and time, below), and Open change, which opens the change through the existing `ServicesRequest` (one open change per services file, as today). No console screen shows a file diff: diffs are seen only in the change's pull request, as today. Nothing runs until the change is approved; then Ansible applies it in dependency order.
- **No legend or action tags, and no duplicated actions** (owner, 2026-12-16): each action appears once, in the section it acts on; there is no install/remove steps banner. Confirmation lives in each action's dialog.
- **Remove** is on each service tab's About card (the fleet agent's card, since it has no tab), never one click from Install. It opens a change that removes the service from the services file. It is refused while another installed service depends on it, saying which. The dialog quotes the catalog's `uninstall` text: Ansible doesn't uninstall (as today). Removing PostgreSQL warns that backups stop and asks for the VM's name.
- **Backups are part of PostgreSQL.** The `backup_agent` role stays a role (its tasks and inputs are unchanged), but its catalog entry gains `part_of: postgres`: the marketplace shows no card for it, Install PostgreSQL sets its inputs (pg_dump weekly at 03:00 by default, pgBackRest or None), and the PostgreSQL tab edits them. Removing postgres removes `backup_agent` in the same change.

## Request VM: a Services step (owner, 2026-12-16)

Request VM gets a **Services** step after the operating system, size and image: the marketplace in compact form (search, category chips, a card with a checkbox per service). Any catalog service can be picked: Docker, PostgreSQL (its inputs and backup settings open in its card when ticked), the GitHub runner, the fleet agent, and future roles with no code change.

- **Cards** show the same as on the Services tab, and only PostgreSQL's opens its inputs and backup settings when ticked. The fleet agent's egress need is one line under the step.
- **Dependencies** are added and locked with the reason ("Added: PostgreSQL needs it"); unticking the service that needed one unlocks it.
- **The same refusals and hints** as the Services tab: the fleet agent is "Not offered" on an image family with no agent release (ADR 0020), changing as the operating system changes; its egress hint names whether the tenant already allows it.
- **One change.** The services chosen are written to `instance_<name>.services.yml` beside the instance file in the request's change, checked with the catalog like any services file, and installed on the first apply: Terraform creates the VM, then the worker runs Ansible for its services in dependency order. A failed service install leaves the VM created and shows Install failed on its card, with Retry.
- The step replaces today's separate "Image and services", "Backups" and "Fleet agent" sections of request.html; the old fleet agent option becomes this card. The fleet agent picked here installs by the same Ansible run as the others, on the first services apply after the VM boots; there is no first-boot enrollment any more (FLEET-AGENT-SERVICE).

## The GitHub runner no longer needs Docker (owner, 2026-12-16)

Only some workflows need Docker, so the runner card shows no dependency and installing it alone adds nothing else. Its tab says "Docker: available to jobs" when the docker service is on the VM, otherwise "Docker: not installed". The role change is [RUNNER-DOCKER-OPTIONAL](runner-docker-optional.md).

## Catalog changes (ADR 0009 amendment, for the owner)

`meta/console.yml` gains three optional fields, checked by `ServiceCatalog` like the others:

- `category`: one of a closed list (runtime, databases, ci, networking, monitoring, storage, mail, agents).
- `icon`: one of a closed list of built-in glyphs (no vendor logos, FR-S.6).
- `part_of`: another role this one is configured through; such a role has no card and is added or removed with its parent.

## Open points for the owner

1. **Remove means "stop managing"** (today's behaviour), not uninstall, except the fleet agent, which really uninstalls and retires its host (owner, 2026-12-16; FLEET-AGENT-SERVICE). Real uninstall tasks per role (`state: absent`) would be a later issue. Keep it?
2. **`part_of` vs merging roles.** Proposed: keep `backup_agent` as its own role and hide it behind postgres. The alternative folds its inputs into the postgres role; simpler catalog, bigger role change.
3. **Default backup on install:** pg_dump weekly at 03:00, as drawn, or None?

## ADRs and requirements to amend

- ADR 0008 and FR-1.3: the fleet agent can be added and removed later, by Ansible, as a service (FLEET-AGENT-SERVICE).

- ADR 0009: the three catalog fields; Remove's meaning; a service tab per installed service; a role may adjust to whether another service is on the VM (the runner and docker, RUNNER-DOCKER-OPTIONAL) without depending on it.
- FR-5.1 and ADR 0018: "set on its Backups tab" becomes "set on its PostgreSQL tab"; FR-5.5 and AC-5.4: the size chart and "full by" estimate are on the PostgreSQL tab.
- [MOVE-RESTARTS-SERVICES](move-restarts-services.md) item 5: Restart services is on the Docker tab, not the Services tab.
- FR-4.2: the services page shows a marketplace and per-service tabs.

## Out of scope

The per-service tabs' contents (their own issues); new roles (each is a reviewed role, ADR 0009); the global Services and Backups pages in the side navigation (the Backups page is removed: owner, 2026-12-17).
