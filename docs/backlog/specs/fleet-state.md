# FLEET-STATE: show each instance's fleet-cmdb state and compliance summary

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3).

## Context

Split from FLEET-API (owner, 2026-12-05): #15 closed with pre-register, read and retire ([ADR 0015](../../decisions/0015-console-uses-fleet-cmdb-operator-api.md)), and this issue tracks showing what fleet-cmdb knows about each host. fleet-cmdb's operator API serves it: `GET /hosts/:id` (scope `hosts:read`) and `GET /hosts/:id/compliance` (scope `compliance:read`, OP-COMPLIANCE, fleet-cmdb#360). Contract: fleet-cmdb's `docs/api/operator/`.

## Scope

- Mockup first (AGENTS.md step 6): the instance page's agent card, and the Agent column on Instances.
- Read on the worker only (ADR 0003), with the fleet-cmdb integration's credential. Add `compliance:read` to it, and to the connection test's expected scopes.
- Match a host by the id the console stored at pre-registration (ADR 0015). Hosts enrolled by hand have no stored id: decide with the owner whether to match them by hostname, read-only.
- Show the compliance summary's caveats as fleet-cmdb lists them; never present a partial count as complete. Wording is "CIS-aligned", never "compliant".
- Reads are not audited in fleet-cmdb; stay well under its 120 reads a minute per credential (cache per refresh, not per page view).

## Acceptance criteria

- [ ] An instance's page shows enrollment state, liveness, agent version and the compliance summary with its caveats, read on the worker with hosts:read and compliance:read.
- [ ] fleet-cmdb out of reach, or a host the console can't match, shows a clear state instead of stale or missing data.
