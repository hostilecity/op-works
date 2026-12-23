# P4-ACCEPT: Phase 4 acceptance and delivery note

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (AC-4.1, AC-4.2, AC-4.3).

## Context

Gate for Phase 5.

## Scope

- Run each criterion.

## Acceptance criteria

- [ ] AC-4.1 to AC-4.3 each have recorded evidence in the delivery note.
- [x] The hand-kept `ansible/hosts` and `group_vars` are removed or marked break-glass only.

## Where it stands (2026-12-23)

From main and its merged pull requests. What only the console's pages can show isn't claimed here.

**Done**
- Built: the roles and their catalog (#116), checks (#149) and services through a change (#152).
- `ansible/hosts` and `group_vars` are gone since #116. `ansible/inventory.py` reads the instances' files, and the README's runs by hand are marked break-glass.
- The owner has approved changes that install a service on four real instances, all the fleet agent (#372, #381, #382, #441). **None that installs PostgreSQL yet.**

**Left**

| What | Who | How long |
|---|---|---|
| AC-4.1, AC-4.2 and AC-4.3: steps 1 to 3 of [the acceptance session](../../runbooks/acceptance-session.md), which also answer #40 | Owner | About 30 minutes, after the session's own preparation |
| Write `docs/delivery/phase-4.md`, which doesn't exist yet, from what the session's script records | Agent | After the owner's part |
