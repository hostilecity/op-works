# P1-DRIFT: drift between git, state and vSphere

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.2, AC-1.2).

## Context

Drift is the console's main read-only value in Phase 1.

## Scope

- Scheduled refresh (default hourly) and on demand.
- Drift shown on the instance and counted on the overview.

## Notes from P1-IMPORT

- The plan job already exists (`Runs::PlanJob`, built in P1-IMPORT). Each run records every instance's git, state and observed values and its planned action on `Instance`. Drift compares those, and plans change nothing.

## Acceptance criteria

- [ ] Changing a VM's memory in vSphere by hand shows it drifted within one refresh (AC-1.2).
- [ ] A refresh never changes anything (it runs `terraform plan -refresh-only` or reads vSphere directly).

## Notes from implementation

- **Where drift comes from.** Each plan's JSON carries two kinds, and the instance page keeps them apart (`Runs::Drift`, stored on `instances.drift`):
  - *outside*: `resource_drift`, a change made in vSphere or Cloudflare by hand (state → refreshed).
  - *unapplied*: `resource_changes` updates, a merged change not applied yet (refreshed → git).
  The part of an update that only puts an outside change back is left out (the same difference, shown once). A replace, or a resource created or deleted, shows as one "Whole resource" row; a resource deleted by hand as "Deleted outside Terraform". `extra_config`, which `modules/vm` lists in `ignore_changes`, is never outside drift.
  An instance missing from git or from state is drifted too ("No longer in git", "Not created yet"); the list counts all three and marks setting drift with a chip.
- **Values shown.** Only named settings (CPUs, memory, disk, guest OS ID, VM name; DNS address, name, proxied) keep their values, shown as "(sensitive)" when the plan marks them so. Any other differing attribute is listed by name alone, since some hold tokens (a VM's `extra_config`) and the plan marks only some values sensitive.
- **A refresh changes nothing.** Plans run `terraform plan -lock=false -detailed-exitcode -out=plan.tfplan` and read it with `terraform show -json`: plan mode refreshes in memory, a plan file never writes state, and the console has no apply in Phase 1. That meets the second criterion without `-refresh-only`, which would hide the unapplied kind.
- **Schedule.** `RefreshPlansJob` runs hourly at minute 7 (`config/recurring.yml`), as the system, skipping a project already planning. Refresh on Instances or on an instance's page starts the same plans (`Runs.refresh_plans!`).
- **Overview count.** `Instance.drifted` is the scope P1-OVERVIEW counts.

## The instance page's layout (owner, 2026-12-11)

The instance page follows the redesign mockups (`docs/mockups/console/instance-v2-*.html`, PR #194): a header with the instance's state, protection, facts (project, address, size, operating system, network) and actions (Resize, Change services, Refresh); a health rail of five signals (configuration, backups, services, fleet agent, disk), each a link to the tab where it is acted on; and tabs by task, carried in `?tab=` so links, redirects and a refused form's answer land on the right one:

- **Overview:** Configuration (this spec's drift card), About (where it is in git, its image, its vSphere guest ID) and Fleet agent.
- **Services:** services and their check, Change services, Sizes.
- **Access**, **Backups**: their cards as before.
- **Settings:** Resize and Retire.

The fleet agent signal says only that the agent was provisioned; liveness stays fleet-cmdb's (FR-1.3, FLEET-STATE).

**Amended (owner, 2026-12-17):** the rail has no Backups or Fleet agent signal. The Services signal sums up the VM's services, PostgreSQL's backups and the fleet agent, worst first (`InstancesHelper#services_signal`): the services file (not recorded, edited by hand, none); then the worst of a drifted or failed services check, a backup check that is a problem or failed, an installed agent offline or stale in fleet-cmdb (read once FLEET-AGENT-SERVICE lands) and PostgreSQL without a backup policy, failure before warning; then no check yet, or N services in sync. The rail is Configuration, Services and Disk.
