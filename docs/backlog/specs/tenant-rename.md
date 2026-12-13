# TENANT-RENAME: "project" becomes "tenant", with legacy tenants keyed `legacy/<name>`

Implementation details for the GitHub issue with this key. Requirements: FR-S.7, FR-S.6, FR-S.4, FR-2.2. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), points 1, 2, 7 and 8 (owner, 2026-12-13). Builds on PROJECT-PAGES, whose pages it renames.

Mockups (`docs/mockups/console/`, with `instance-page.css`, `instances-table.css`, `projects.css` and `topbar.css`):

- `tenants.html`: the list, with a new and a legacy tenant of the same name.
- `tenant-legacy.html`: a legacy tenant's page.
- `tenant-request.html`: the duplicate-name refusal (the zone select is VM-DNS-ZONE's).

`projects.html`, `project.html` and `project-legacy.html` are replaced by these and are gone. `project-access.html`, `project-activity.html`, `project-backups.html` and `project-creating.html` keep their design with "Tenant" in the navigation.

## Scope

- **The words.** Every screen, flash, page title, job title, log line and doc that says "project" for this concept says "tenant":
  - the navigation (Projects becomes Tenants, `ApplicationHelper::NAV`);
  - the lists' Project filters, which become Tenant filters (`project_filter` becomes `tenant_filter`);
  - the bell, Activity, Overview, Services and Instances;
  - the request form, and every refusal.

  `grep -rni project console/app console/config docs/` is empty afterwards, except: the legacy roots' paths (`tf-config/projects/`), the system roots (`network`, `host`), "network project" where it names that root, and historical text in ADRs.
- **The code.**
  - `Projects` becomes `Tenants::Roots`: the tenant roots from `tenants` rows, plus `network` and `host`. `ProjectPage` becomes `TenantPage`, `ProjectsController` becomes `TenantsController#index`/`#show`, and the old `TenantsController` actions become `TenantNetworksController`, or join it.
  - `Runs::Parameters` kinds `project` and `terraform_project` become `tenant` and `root`, and the job types' parameters follow.
  - Lock keys become root paths (`terraform:tf-config/projects/fleet`).
- **Routes.** `/tenants`, `/tenants/:name`, `/tenants/legacy/:name`, `/tenants/new`, and each tenant's actions under its path. `/projects` and `/projects/:name` redirect (301) to `/tenants` and `/tenants/legacy/:name`. An unknown name is a 404.
- **The tenants table holds every tenant.** Legacy rows come from the migration below: `legacy: true`, `root: tf-config/projects/<name>`, `state_prefix: projects/<name>`, no network columns. `Projects.vm` (from `config/console.yml`) goes. Boot checks that each legacy row's root folder exists and that `projects:` is gone from `console.yml`.
- **Legacy tenants are never converted.** Create tenant never lists one (TENANT-CREATE takes a name, not a project), and `Tenant` validates that a legacy row has no posture, VLAN or /28.
- **Display.** A `tenant_label(tenant)` helper renders the name, plus a `Legacy` pill (`.pill.off`) for a legacy one. Every place that shows a tenant uses it: list rows, page headers and breadcrumbs, filter options ("fleet (Legacy)"), run and change titles, the bell and audit rows.
- **Legacy tenant page** (`tenant-legacy.html`):
  - the header has the Legacy tag, the legacy /24s its VMs are on, its root path, and one action, **Move VMs out**, which goes to the first VM's Settings tab, Move section;
  - no Request VM and no Create tenant or convert;
  - a callout says why;
  - its VMs table's Network column links each VM's move;
  - its Delete card is LEGACY-TENANT-DELETE's, drawn disabled with its reason until then.
- **Unique VM names (point 8).** `VmRequest` refuses a name that any current instance or pending request or move has in any tenant, saying where: "web is already a VM in tenant shadetree (Legacy)", with a link to it. A unique partial index on `instances(name) WHERE removed_at IS NULL` backs it.

## The key migration

One migration, one transaction. It first refuses, changing nothing, if:

- any `tenants` row exists;
- any run is queued or running;
- two current instances share a name.

Then:

| Table | Column | Becomes | Rewrite |
|---|---|---|---|
| `instances` | `project` | `tenant` | `homealert`, `fleet`, `shadetree`, `platform` become `legacy/<name>` |
| `instance_services` | `project` | `tenant` | same |
| `backup_checks` | `project` | `tenant` | same; index renamed |
| `service_checks` | `project` | `tenant` | same |
| `size_samples` | `project` | `tenant` | same |
| `runs` | `project` | `root` | same; `network` and `host` unchanged; `parameters` key `project` becomes `tenant` (or `root` where it was a `terraform_project`), with the value rewritten |
| `change_requests` | `project` | `root` | same; `files[*].tenants.project` becomes `files[*].tenants.tenant`; add `source_root` (null) for TENANT-MOVE |
| `alerts` | `key` | `key` | `sizes.<p>.<vm>.<hash>`, `backups.<p>.<vm>`, `restore_test.<p>.<vm>` become `sizes.<vm>.<hash>`, `backups.<vm>`, `restore_test.<vm>` (`Alerts::CheckJob` builds them that way from now on) |
| `tenants` | `project` | `key` | reshaped: `key` (unique), `name`, `legacy`, `root`, `state_prefix`, `held_by` (TENANT-MOVE), `deleted_at`; posture, VLAN, /28 and state nullable, required for new tenants by validation; the four legacy rows inserted |

It also:

- **Audit:** appends one audit event, `tenants.renamed`, with the mapping in its changeset. No audit row is updated (FR-S.4); the database's trigger would refuse it anyway. The audit page shows a plain `fleet` in an entry from before that event as tenant fleet (Legacy).
- **Ansible:** `ansible/inventory.py` walks `tf-config/tenants/*/` and `tf-config/projects/*/`, skipping `network` and `host`. It names groups `tenant_<name>` and `tenant_legacy_<name>`, and the host variable `instance_tenant` (the key). `Runs::AnsibleWork` matches on it.
- **`config/console.yml`:** `projects:` removed; `console_vm: { tenant: legacy/platform, name: console }`; `imported_instances` keyed `legacy/<name>`.
- **Down:** reverses it, refused once a non-legacy tenant exists.

## Edge cases

- **A tenant row from ADR 0021** (a VLAN being added to a project) blocks the migration. Main's tenants file is empty today; the owner cancels or clears the row from the project's page first, on the release before this one.
- **Generated file paths** don't change for legacy tenants (`tf-config/projects/<name>/instance_<vm>.tf`). `Generated::Writer.path_for` takes the tenant's root.
- **Bookmarks** to `/projects/fleet` land on `/tenants/legacy/fleet`, even once a new tenant `fleet` exists.
- **The bell, Activity and the audit log** show the name with the Legacy pill, never the raw key.

## Test notes

- A migration spec: the rewrite of every listed column and JSON key, the three refusals, the audit event, and that no audit row changed. Down too.
- Request specs: `/tenants/legacy/fleet` and `/tenants/fleet` show different tenants with the same heading text, one with the Legacy pill; `/projects/fleet` redirects; an unknown name is a 404.
- A request for a name another tenant's VM has is refused with that tenant named. A race between two requests of one name is stopped by the index.
- `ansible/tests`: the inventory over a tree with a legacy and a new tenant of the same name.
