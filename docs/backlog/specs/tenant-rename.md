# TENANT-RENAME: "project" becomes "tenant", with legacy tenants keyed `legacy/<name>`

Implementation details for the GitHub issue with this key. Requirements: FR-S.7, FR-S.6, FR-S.4, FR-2.2. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), points 1, 2, 7 and 8 (owner, 2026-12-13), and the owner's answer of the same day that Create tenant stays on, so an ADR 0021 tenant is mapped. Builds on PROJECT-PAGES, whose pages it renames.

Mockups (`docs/mockups/console/`, with `instance-page.css`, `instances-table.css`, `projects.css`, `tenants.css` and `topbar.css`):

- `tenants.html`: the list, with a new and a legacy tenant of the same name.
- `tenant-legacy.html`: a legacy tenant's page.
- `tenant-request.html`: the duplicate-name refusal (the zone select is VM-DNS-ZONE's).

- `tenant-access.html`, `tenant-activity.html` and `tenant-backups.html`: a tenant's other tabs (renamed from `project-*.html`).
- `instances-project.html`: the Instances list's Tenant filter, with fleet and fleet (Legacy) as separate options.

`projects.html`, `project.html` and `project-legacy.html` are replaced and gone.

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
- **Routes.** `/tenants`, `/tenants/:name`, `/tenants/legacy/:name`, `/tenants/new`, and each tenant's actions under its path. An unknown name is a 404. Old routes redirect (301) and keep their query string (`?tab=` and filters):

  | Old | New |
  |---|---|
  | `/projects` | `/tenants` |
  | `/projects/:name` | `/tenants/legacy/:name` |
  | `/projects/tenant/new` | `/tenants/new` |
  | `/projects/:project/tenant` and the rest of `/projects/:project/tenant/*` | `/tenants/:project` when the migration mapped that project's tenant, else `/tenants/legacy/:project`. Their POST actions answer 410 Gone with a link. |
- **The tenants table holds every tenant.** Legacy rows come from the migration below: `legacy: true`, `root: tf-config/projects/<name>`, `state_prefix: projects/<name>`, no network columns. `Projects.vm` (from `config/console.yml`) goes. Boot checks that each legacy row's root folder exists and that `projects:` is gone from `console.yml`.
- **Legacy tenants are never converted.** Create tenant never lists one (TENANT-CREATE takes a name, not a project), and `Tenant` validates that a legacy row has no posture, VLAN or /28.
- **Display.** A `tenant_label(tenant)` helper renders the name, plus a `Legacy` pill (`.pill.off`) for a legacy one. Every place that shows a tenant uses it: list rows, page headers and breadcrumbs, filter options ("fleet (Legacy)"), run and change titles, the bell and audit rows.
- **Legacy providers.tf.** VM-DNS-ZONE's hand edit removes `tenant_port_group` and the `tenants` variable from the four legacy roots (accepted by the owner, 2026-12-13). Until it lands, a new tenant called fleet would hand its port group to `projects/fleet`, so TENANT-CREATE waits for it. A legacy root holding VMs of a mapped tenant (below) keeps the two lines until they've moved out.
- **Legacy tenant page** (`tenant-legacy.html`):
  - the header has the Legacy tag, the legacy /24s its VMs are on, its root path, and one action, **Move VMs out**, which goes to the first VM's Settings tab, Move section;
  - no Request VM and no Create tenant or convert;
  - a callout says why;
  - its VMs table's Network column links each VM's move;
  - its Delete card is LEGACY-TENANT-DELETE's, drawn disabled with its reason until then.
- **Unique VM names (point 8).** `VmRequest` refuses a name that any current instance or pending request or move has in any tenant, saying where: "web is already a VM in tenant shadetree (Legacy)", with a link to it. A unique partial index on `instances(name) WHERE removed_at IS NULL` backs it.

## The key migration

One migration, one transaction. It first refuses, changing nothing, if:

- a `tenants` row is `creating` or `deleting`, or a `kind: tenant` change is open: "Tenant fleet is part-way through being created: finish or close change #41 first.";
- any run is queued or running;
- two current instances share a name.

### An ADR 0021 tenant is mapped

The owner kept ACCESS-SEGMENTS' Create tenant on (2026-12-13), so a project may have a tenant (a `tenants` row keyed by the project, state `ready` or `awaiting_assignment`) when this runs. The migration maps each one into a **new tenant with the project's name**, instead of refusing:

- **The row** becomes `key: <p>`, `name: <p>`, `legacy: false`, `root: tf-config/tenants/<p>`, `state_prefix: tenants/<p>`, `root_written: false`. Its posture, VLAN, /28, interface and state are kept.
- **ESXi, OPNsense and the tenants file need nothing.** ADR 0021 named its objects after the project (`t_<p>`, `opw_t_<p>`, the tenants file key `<p>`), which are exactly a new tenant `<p>`'s names (ADR 0023 point 7). No file changes and no plan runs.
- **The legacy row** `legacy/<p>` is inserted as for every project. Rows keyed by the project are rewritten to `legacy/<p>` as in the table below, except the tenant's own: `kind: tenant` changes (`root` and `files[*].tenants.project`) and `tenant_assign` runs (`parameters.project`) get the plain key `<p>`.
- **Its VM root** is written by TENANT-CREATE's **Write its root** change, with a plan that must show no changes. Until then the tenant page says "its VM root isn't written yet", and Request VM and moves into it are refused. No VM can be requested anywhere between this release and TENANT-CREATE's, as for any tenant.
- **VMs already requested into it** have files in `tf-config/projects/<p>/` with `network = "tenant"`. They become `legacy/<p>`'s VMs (an instance belongs to the root that holds its file) and keep running on tenant `<p>`'s VLAN:
  - `projects/<p>/providers.tf` keeps `tenant_port_group = var.tenants["<p>"]`: VM-DNS-ZONE's hand edit leaves those two lines in that root, with a comment saying why;
  - tenant `<p>`'s capacity counts them, as VMs on its /28;
  - each leaves with a TENANT-MOVE into tenant `<p>` that has no card change, no rule change and no restart;
  - once none is left, a reviewed hand edit removes the two lines, and only then can tenant `<p>` be deleted (TENANT-CREATE's refusal).
- **Why it's safe:** nothing outside the database is renamed, recreated or planned; the only line shared between a legacy root and a new tenant names that tenant itself; and TENANT-CREATE refuses a second tenant named `<p>`.
- **The audit event** lists each mapped tenant beside the legacy keys.

### The rewrite

Every project-keyed column:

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
| `tenants` | `project` | `key` | reshaped: `key` (unique), `name`, `legacy`, `root`, `state_prefix`, `root_written`, `deleted_at`; posture, VLAN, /28 and state nullable, required for new tenants by validation; the four legacy rows inserted, and any ADR 0021 row mapped (above) |

It also:

- **Audit:** appends one audit event, `tenants.renamed`, with the mapping in its changeset. No audit row is updated (FR-S.4); the database's trigger would refuse it anyway. The audit page shows a plain `fleet` in an entry from before that event as tenant fleet (Legacy).
- **Ansible:** `ansible/inventory.py` walks `tf-config/tenants/*/` and `tf-config/projects/*/`, skipping `network` and `host`. It names groups `tenant_<name>` and `tenant_legacy_<name>`, and the host variable `instance_tenant` (the key). `Runs::AnsibleWork` matches on it.
- **`config/console.yml`:** `projects:` removed; `console_vm: { tenant: legacy/platform, name: console }`; `imported_instances` keyed `legacy/<name>`.
- **Down:** reverses it, rebuilding the alert keys with the tenant (`backups.<p>.<vm>` and so on), and turns a mapped tenant back into its project's row. It refuses once a tenant has been created since, a mapped tenant's root is written, or a legacy row has `deleted_at`.

## What needs no rewrite, and why

| What | Why it stays |
|---|---|
| Access files (`tf-config/projects/network/access_<vm>.tf`) | Keyed by VM name. Their content names the VM's host alias and, for a tenant VM, `opw_t_<name>`, which only new tenants have. |
| `change_requests.target_path` | Legacy roots keep their paths (`tf-config/projects/<name>/...`), so every recorded path stays true. |
| `audit_events.target_label` | Append-only (FR-S.4). Labels are display strings ("Instance fleet"), shown as recorded. |
| Solid Queue keys | `ProposeJob`'s `plan:<project>` and `RestoreTestJob`'s `ansible:<project>:<vm>` are computed when a job is enqueued. The migration refuses while any run is queued or running, so no live semaphore holds an old key. New keys are `plan:<root path>` and `ansible:<vm>`. |
| The tenants file | Empty on main (`tenants = {}`). It's keyed by plain names from now on. |

Two hard-coded uses change with the rename:

- `Runs::InstanceSync#record` (`instance_sync.rb:37`) marks the console protected by `@project == "platform"`. It reads `console_vm` instead: `{ tenant: legacy/platform, name: console }`.
- `ChangeRequest.agent_version_project` takes `console.yml`'s first project. It becomes `agent_version_root`: the console VM's tenant root, which always exists while the console runs.

## Edge cases

- **A tenant row from ADR 0021** is mapped (above), since Create tenant stays on (owner, 2026-12-13). Only one part-way through a step stops the migration, until its change is finished or closed.
- **A mapped tenant whose name is reserved** can't happen: the projects are homealert, fleet, shadetree and platform.
- **Generated file paths** don't change for legacy tenants (`tf-config/projects/<name>/instance_<vm>.tf`). `Generated::Writer.path_for` takes the tenant's root.
- **Bookmarks** to `/projects/fleet` land on `/tenants/legacy/fleet`, even once a new tenant `fleet` exists.
- **The bell, Activity and the audit log** show the name with the Legacy pill, never the raw key.

## Test notes

- A migration spec: the rewrite of every listed column and JSON key, the three refusals, the audit event, and that no audit row changed. Down too.
- Mapping specs: a `ready` project tenant with no VM becomes tenant `<p>` beside `legacy/<p>`, with its tenant changes keyed `<p>`; one with a VM in `projects/<p>` keeps that VM as `legacy/<p>`'s, counted in `<p>`'s capacity; a `creating` one refuses.
- Request specs: `/tenants/legacy/fleet` and `/tenants/fleet` show different tenants with the same heading text, one with the Legacy pill; `/projects/fleet` redirects; an unknown name is a 404.
- A request for a name another tenant's VM has is refused with that tenant named. A race between two requests of one name is stopped by the index.
- `ansible/tests`: the inventory over a tree with a legacy and a new tenant of the same name.
