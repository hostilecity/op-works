# FLEET-API: fleet-cmdb operator API for pre-registration and host state

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3).

## Context

Only fleet-cmdb's dashboard can issue enrollment tokens today, and its API has agent endpoints only. [ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md). This issue tracks work that happens in the fleet-cmdb repository.

## Scope

- Open the matching issue, spec and ADR in fleet-cmdb; this repository does not decide fleet-cmdb's design.
- Needed calls: pre-register (name, hostname, tags) returning a single-use token; get host (enrollment state, liveness, agent version, machine ID); get CIS results summary for a host; retire a host.
- One revocable, scoped service credential; every use audited in fleet-cmdb with the console as actor.
- **Optional, after the MVP** (owner, 2026-11-22). Nothing waits for it: the MVP uses a pasted pre-registration token ([ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)). Proposed in fleet-cmdb as its ADR 0033 (hostilecity/fleet-cmdb#279), left open.

## Acceptance criteria

- [ ] The work is specified, decided (ADR) and merged in fleet-cmdb under that repository's rules, and this issue links it.
- [ ] The console's service credential can do exactly those four things and nothing else.
