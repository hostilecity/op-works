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
  An instance missing from git or from state is drifted too ("No longer in git", "Not created yet"); the list counts all three and marks setting drift with a chip.
- **Values shown.** Only named settings (CPUs, memory, disk, guest OS ID, VM name; DNS address, name, proxied) keep their values. Any other differing attribute is listed by name alone, since some hold tokens (a VM's `extra_config`) and the plan marks only some values sensitive.
- **A refresh changes nothing.** Plans run `terraform plan -lock=false -detailed-exitcode` with no `-out`: plan mode refreshes in memory and never writes state, and the console has no apply in Phase 1. That meets the second criterion without `-refresh-only`, which would hide the unapplied kind.
- **Schedule.** `RefreshPlansJob` runs hourly at minute 7 (`config/recurring.yml`), as the system, skipping a project already planning. Refresh on Instances or on an instance's page starts the same plans (`Runs.refresh_plans!`).
- **Overview count.** `Instance.drifted` is the scope P1-OVERVIEW counts.
