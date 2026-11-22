# ADR 0009: Services are Ansible roles with closed inputs

- Status: Proposed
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
