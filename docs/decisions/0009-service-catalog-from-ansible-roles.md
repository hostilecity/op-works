# ADR 0009: Services are Ansible roles with closed inputs

- Status: Proposed; amended by SERVICES-MARKETPLACE (2026-12-16, below, for the owner's approval): the catalog's `category`, `icon` and `part_of`, what Remove means, a tab per applied service, and services chosen at request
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
- **A tab per applied service.** A service Ansible installs gets its own tab on the VM's page once it is on main and applied (its latest services apply or first install didn't fail on it). The Backups tab goes: its card is on the PostgreSQL tab.
- **Services chosen at request.** Request VM's Services step writes the chosen services (and what they need) to `instance_<name>.services.yml` in the request's own change, beside the instance file, checked with the catalog like any services file. Once that change's apply has created the VM, the worker installs them in a run of its own, the new job type `service_install`: Ansible from main, limited to the new host, first `first_boot.yml` (it waits for SSH and cloud-init and changes nothing), then `playbook.yml`. It needs no second approval: the services file was in the approved change, and the run applies main as merged. A failure leaves the VM created; its Services tab shows Install failed at the task Ansible stopped at, and Retry runs `service_install` again. **For the owner:** Retry, like the first run, applies main's `ansible/` as it is then, which may have changed since the request was approved; the alternative is to make Retry open a services change instead.

