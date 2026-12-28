# ADR 0009: Services are Ansible roles with closed inputs

- Status: Proposed; amended by SERVICES-MARKETPLACE (2026-12-16, below, for the owner's approval): the catalog's `category`, `icon` and `part_of`, what Remove means, a tab per installed service, and services chosen at request, installed without a second approval only while main matches the approved request; amended by FLEET-AGENT-SERVICE (2026-12-17, below, for the owner's approval): the fleet agent is an Ansible role, Remove may uninstall, and an image-family gate; amended by CLOUDFLARE-TUNNEL-SERVICE (2026-12-17, below; its spec approved by the owner, 2026-12-17): two input types, an icon, and a services change that carries the tunnel's Terraform; amended by RUNNER-DOCKER-OPTIONAL (2026-12-18, below, for the owner's approval): a role may read whether another service is on the same instance to adjust itself; amended by PLAUSIBLE-SERVICE (2026-12-22, below, for the owner's approval): one input type, `hostname`; amended by INSTANCE-MAINTENANCE (2026-12-22, below, for the owner's approval with its build): one thing a role keeps from the instance itself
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

## Amendment: the fleet agent as a service (FLEET-AGENT-SERVICE, 2026-12-17; for the owner's approval)

The owner decided on 2026-12-16 that the fleet agent is a marketplace card like the others, added and removed at any time (mockups `services-v3-marketplace.html`, `services-v3-remove.html`, `services-v3-request.html`, PR #285).

- **`fleet_agent` is an Ansible role** with install and uninstall tasks (`installed_by: ansible`), no inputs: its one-time token is set by the worker in the run's environment, never in a services file (ADR 0008 and 0015 as amended). `installed_by: cloud-init` stays a valid value, but no role uses it.
- **Three more optional catalog fields,** checked by `ServiceCatalog` like the others:
  - `removes`: what Remove means, `stop_managing` (the default, as before) or `uninstall`. A services change that takes out a role that uninstalls records it, and its apply plays that role's uninstall (`ansible/fleet_agent_remove.yml`, limited to the VM and refusing more than one host) before the services. Only `fleet_agent` uninstalls for now; its Remove also retires the host in fleet-cmdb, and asks for the VM's name.
  - `family_gate`: one of a closed list, today only `fleet_agent`: the role isn't offered on a VM whose image family has no agent release (`fleet_agent_since` in `config/image_families.yml`, ADR 0020); the card says why ("No agent release supports Ubuntu 26.04 LTS yet"). A VM whose family isn't known is offered it: the agent's own preflight refuses an OS it doesn't support and changes nothing.
  - `egress`: the destinations the role needs out of a protected or private tenant, in words, which its card and Install dialog show (the agent: raw.githubusercontent.com and fleet-cmdb's agent API). Replaced on 2026-12-27 by `reach` (SERVICE-REACH, [its spec](../backlog/specs/service-reach.md)): the same destinations as a list, each with its hosts, port and aliases, which the console compares with the tenant's rules and adds in the same change.
- **No tab for the fleet agent.** Its installed card says whether fleet-cmdb has the host online and links there, with Remove on the card.

## Amendment: Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE, 2026-12-17; its spec approved by the owner, 2026-12-17)

The owner decided that Cloudflare Tunnel is a marketplace app whose tunnel and routes' DNS records are Terraform beside its services file (spec `docs/backlog/specs/cloudflare-tunnel-service.md`, mockups `docs/mockups/console/services-v3-tunnel*.html`, PR #316). What the catalog gains for it:

- **Two input types,** checked by `ServiceCatalog` and `ansible/inventory.py` alike: `label`, one lowercase name of letters, digits and hyphens (the tunnel's name); and `routes`, a non-empty list of `{ hostname, vm, port, scheme }`, no hostname twice, `scheme` `https` or `http`. The inventory adds each route's `origin`, the name it gives that instance. A `routes` input is never typed in a dialog: the role's tab sets it.
- **One more icon,** `tunnel`.
- **`cloudflare_tunnel` removes with `uninstall`:** its apply plays `ansible/cloudflare_tunnel_remove.yml` (limited to the VM, refusing more than one host) before Terraform destroys the tunnel.
- **A services change may carry the tunnel's file,** `instance_<vm>.tunnel.tf` (ADR 0004), written or deleted beside the services file; its check is Terraform's plan and Ansible's, under one approval, and its apply runs Terraform, then Ansible. It isn't offered at request: its tunnel is created by its own install's change.

## Amendment: a role that adjusts to another service (RUNNER-DOCKER-OPTIONAL, 2026-12-18; for the owner's approval)

The owner decided on 2026-12-16 that the GitHub runner doesn't need Docker, and approved building it on 2026-12-18 (spec `docs/backlog/specs/runner-docker-optional.md`, #296).

- **`depends_on` keeps its meaning,** "must be on the same instance": `github_runner` now has none.
- **A role may read whether another service is on the same instance** and adjust itself, from the inventory's per-service groups (`inventory_hostname in groups['<service>']`), never from what happens to be installed. `github_runner` puts its user in the docker group, and installs the Docker clean-up, only when the instance's services include docker, and takes both away when they don't. Since a services change's apply plays every service on the instance, adding or removing the other service reruns the role that reads it.

## Amendment: a hostname input (PLAUSIBLE-SERVICE, 2026-12-22; for the owner's approval)

The owner asked on 2026-12-22 for Plausible as a marketplace service (spec `docs/backlog/specs/plausible-service.md`). It needs one input the catalog had no type for:

- **`hostname`:** one lowercase public hostname, with no scheme, port, path or wildcard, checked by `ServiceCatalog` and `ansible/inventory.py` with the pattern a tunnel route's hostname already has. It names where a service is opened; it creates no DNS record, tunnel route or access rule.

## Amendment: maintenance mode (INSTANCE-MAINTENANCE, 2026-12-22; for the owner's approval)

> What Ansible applies is main's services file and roles, with one thing kept from the instance itself: the names in maintenance, whose hostnames go to the maintenance page. They aren't part of what an approval binds to, since a services change neither adds nor removes one, but for an instance in maintenance that it gives its first route on that tunnel: its name goes in with the route.

With MAINTENANCE-JSON (the owner approved keeping the JSON out of git on 2026-12-27; the wording is the build's) a name's JSON is kept, and goes in with a first route, the same way.

## Amendment: the systems a role installs on (UBI-ROLES, 2026-12-27; ADR 0020 section 8)

- **`platforms`:** the image families a role was run on, checked by `ServiceCatalog` against `config/image_families.yml`. A role that lists none is Debian 13's. The console refuses to install a service on an instance of another family, or to change its settings there, and `ansible/inventory.py` refuses its run on that host.
