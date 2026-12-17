# P4-ROLES: service catalog from today's task files

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.3, AC-4.1).

## Context

[ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Screen: [Services](../../mockups/console/services.html) (its /services page is removed: services are managed on each instance's page, owner, 2026-12-17).

## Scope

- Move `ansible/tasks/*.yml` into `ansible/roles/<name>/` with `meta/console.yml`.
- Turn `group_vars/shadetree_*.yml` into instance inputs; keep a generated inventory for break-glass runs.
- The postgres role keeps the optional **Kamal network** input (`postgres_kamal_network`, `postgres_kamal_subnet`, today in `group_vars/shadetree.yml`; the console VM uses it too, ADR 0011): create the network with the fixed subnet, stop on a different existing one, and join the container to it. The input is a closed schema, a name and a /24.

## Design (owner, 2026-12-06)

- **Roles.** `ansible/roles/docker` and `ansible/roles/postgres` replace `tasks/*.yml`. Variable names are unchanged, so the role on an existing host is the task file it replaces. Both are idempotent: Docker restarts only from a handler, and PostgreSQL reads before it writes, and those reads run in check mode too:
  - it looks for the user;
  - it tests the password over the container's own address (the image trusts `127.0.0.1`, so a loopback test proves nothing);
  - it lists the databases.

  `docker_container_exec` has no check mode, so in `--check` each write it would make is reported as a change and not run. So `--check --diff` reports drift only, which P4-INSTALL's Check relies on. The password goes in through the environment and psql's `\getenv`, never a command line or the log. The role asserts its identifiers itself, and a run fails on an inventory the script refuses (`unparsed_is_failed`).
- **Catalog entries.** Each role's `meta/console.yml` has these fields: name, title, version, description, `installed_by` (`ansible` or `cloud-init`), `depends_on`, inputs, ports, check, uninstall. Inputs use a closed set of types:
  - `identifier`, and `identifiers` (a list of them);
  - `subnet24`, a private IPv4 /24;
  - `secret`, which names an environment variable and never holds the value.

  `together_with` pairs two optional inputs. Each input is the role variable `<role>_<input>`. The console reads the entries with `ServiceCatalog`.
- **The fleet agent** has an entry with `installed_by: cloud-init` and no tasks. cloud-init installs it at first boot (ADR 0008), and fleet-cmdb reports it. The backup agent's role and entry come with P5-AGENT (#42).
- **Instance inputs.** These are in `tf-config/projects/<project>/instance_<name>.services.yml`, generated with the same header and checksum as instance files (`Generated::ServicesFile`). This PR converts the old `group_vars` into the files for security, fleet, shadetree, stg-shadetree and console; sandbox and lb run no service. Writing them from the console's form, and the writer allowing their path, come with P4-INSTALL.
- **Inventory.** `ansible/inventory.py` is a dynamic inventory that reads the instance and services files. It refuses a services file that wasn't generated, was edited, or names inputs the catalog doesn't allow. Each service is a group, each project is `project_<project>`, and a secret becomes an `env` lookup. The worker and break-glass runs use the same script (`ansible.cfg`), and `ansible/hosts` and `group_vars` are removed.

## Acceptance criteria

- [ ] Running the new roles against the existing hosts in `--check` mode shows no changes.
- [ ] Installing PostgreSQL on a new VM produces the same databases (including `_cable`) and user as today's `shadetree_staging` setup (AC-4.1).
- [ ] With the Kamal network input set, the `kamal` network has the given subnet and the postgres container is on it.
