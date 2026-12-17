# ADR 0009: Services are Ansible roles with closed inputs

- Status: Proposed; amended by SERVICES-MARKETPLACE (2026-12-16, below, for the owner's approval): the catalog's `category`, `icon` and `part_of`, what Remove means, a tab per installed service, and services chosen at request, installed without a second approval only while main matches the approved request; **amendment proposed by CLOUDFLARE-TUNNEL-SERVICE (2026-12-17; proposed, for the owner's approval): a service input that names other VMs' ports, and a change that writes the services file and access files together** (below)
- Decision issue: DEC-09
- Requirements: `FR-4.1`, `FR-4.2`, `FR-4.3`, `AC-4.1`, `AC-4.2`, `AC-4.3`

## Context

`ansible/playbook.yml` runs two task files (Docker, the Postgres container) against a static inventory with per-environment `group_vars`; passwords come from environment variables. The owner wants these as services that can be applied to a VM from the console, like fleet-cmdb's allowlisted tasks (fleet-cmdb ADR 0014).

## Decision

- Each service is a role in `ansible/roles/<name>/` with a catalog entry (`meta/console.yml`): version, description, typed inputs with defaults, which inputs are secrets, dependencies, ports, a check, and uninstall behaviour.
- An instance's desired services and non-secret inputs are a generated file beside its Terraform (`tf-config/projects/<project>/instance_<name>.services.yml`), changed through pull requests. Secrets are named there and injected by the worker at run time.
- The worker generates the inventory from instances and runs `ansible-playbook --limit <host> --tags <service>`, with `--check --diff` for drift.

Rejected: AWX or Semaphore (a second app with its own state and credentials); free-form playbook runs (against the catalog-only rule, ADR 0003).

## Consequences

- Today's task files become roles, with a migration check that shows no changes on the existing hosts.
- A new service is a reviewed role plus a catalog entry, never a setting.

## Amendment: the marketplace (SERVICES-MARKETPLACE, 2026-12-16; for the owner's approval)

The owner asked for a VM's services as an app marketplace, with backups part of PostgreSQL and a tab per installed service, and approved the mockups (`docs/mockups/console/services-v3-*.html`, PR #285). What the console builds for it:

- **Three optional catalog fields,** checked by `ServiceCatalog` like the others (an unknown value refuses the catalog):
  - `category`: one of a closed list, `runtime`, `databases`, `ci`, `networking`, `monitoring`, `storage`, `mail`, `agents`. It groups and filters a card; a role without one shows under All only.
  - `icon`: one of a closed list of the console's own glyphs, `container`, `database`, `runner`, `agent`, `network`, `monitor`, `storage`, `mail`, `box` (the default). No vendor logos (FR-S.6).
  - `part_of`: another role this one is configured through. It must also be in `depends_on`, and the parent may not itself be part of another. Such a role has no card and no tab; installing its parent sets its inputs, and removing its parent removes it in the same change. `backup_agent` is `part_of: postgres`: it stays its own role, its tasks and inputs unchanged, and Install PostgreSQL sets its backups (pg_dump weekly at 03:00 unless the dialog says otherwise, or none).
  Every role's `meta/console.yml` has a `category` and an `icon`.
- **Install, Edit and Remove change one service** and still open one change of the whole services file, through the same flow (Ansible checks it, the owner approves it, Ansible applies it). Install adds the dependencies the VM hasn't got in the same change; the playbook installs them first. No console screen shows the file's diff: it is seen in the pull request.
- **Remove means "stop managing", as before:** the change takes the service out of the services file, and Ansible stops checking it; nothing is uninstalled, and the dialog quotes the entry's `uninstall` text, which says what stays and what to do by hand. Remove is refused while another installed service depends on the service (its parts aside). Removing a role that has parts (PostgreSQL) says what stops with it and asks for the VM's name (FR-S.3). The fleet agent, which really uninstalls, is FLEET-AGENT-SERVICE's amendment, not this one.
- **A tab per applied service.** A service Ansible installs gets its own tab on the VM's page once it is on main and applied, or once its install has failed (so its settings can be changed and it can be removed there). The Backups tab goes: its card is on the PostgreSQL tab.
- **Services chosen at request.** Request VM's Services step writes the chosen services (and what they need) to `instance_<name>.services.yml` in the request's own change, beside the instance file, checked with the catalog like any services file. When that change's apply has created the VM, it records what the request's approval covers of its services: the services file and the `ansible/` tree on main at the merge, fingerprinted as a services change's check is (`ServicesPlan`). The worker then installs them in a run of its own, the new job type `service_install`, for that request change: Ansible from main, limited to the new host, first `first_boot.yml` (it waits for SSH and cloud-init and changes nothing), then `playbook.yml`. It needs no second approval **only while main's services file and `ansible/` tree have that fingerprint**; otherwise it installs nothing and fails as needing approval, and a services change (checked by Ansible, approved with a second factor, applied by `service_apply`) installs them instead: Check and approve on the Services tab opens one that writes nothing, checking main's services file and `ansible/` tree as they are, with no pull request to merge (SERVICES-CHECK-APPROVE, 2026-12-16), which is the way on for a service with no settings to edit (Docker); Edit settings opens one with new settings. A failure leaves the VM created; its Services tab shows Install failed at the task Ansible stopped at, and the failed service keeps its tab, with Edit settings and Remove. Retry runs `service_install` again only while that install is what failed last, it wasn't refused for a changed fingerprint, and no services change has been applied to the VM since; otherwise the way on is a services change (Edit settings, or Plan again on a failed one). A setting that has to change (the runner's one-hour registration token, say) is always a services change.

## Amendment proposed: inputs that open rules (CLOUDFLARE-TUNNEL-SERVICE, 2026-12-17; proposed, for the owner's approval)

The Cloudflare tunnel's routes (spec `docs/backlog/specs/cloudflare-tunnel-service.md`) are a service input that names other VMs' exposed ports: `routes`, a list of `{ hostname, vm, port, scheme }`, checked against the catalog like any input, `vm` a VM in a non-legacy tenant and `port` the name of one of its exposures.

- **One change for a route.** Adding, editing or removing a route writes the edge VM's services file and each affected target tenant's `access_tenant_<name>.tf` (the source-`edge` rule gains or loses that target, ACCESS-PORTS) in one change with one approval. Its check runs the network project's plan and Ansible's `--check --diff`; its apply runs the rule first, then `service_apply`, then the DNS step (ADR 0003's amendment); a removal runs the other way.
- **The rule follows the routes.** A target some route uses can't be unticked in the tenant's Edit rule, nor its exposure removed; each refusal names the route.
- Rejected: two linked changes (a services change and an access change) for one route: two approvals, and a window where one is applied without the other.
