# FLEET-STATE: show each instance's fleet agent install status, linking to its fleet-cmdb host

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3).

## Context

Split from FLEET-API (owner, 2026-12-05): #15 closed with pre-register, read and retire ([ADR 0015](../../decisions/0015-console-uses-fleet-cmdb-operator-api.md)), and this issue tracks showing each host's agent state. fleet-cmdb's operator API serves it: `GET /hosts/:id` (scope `hosts:read`). Contract: fleet-cmdb's `docs/api/operator/`.

**Owner, 2026-12-06:** no compliance scores in op-works. The console shows the agent's install status and links to the host in fleet-cmdb, where hardening and vulnerability results stay (FR-3.2). `compliance:read` is not requested.

## Scope

- Mockup first (AGENTS.md step 6): the instance page's agent card, and the Agent column on Instances.
- Read on the worker only (ADR 0003), with the fleet-cmdb integration's credential and `hosts:read` only.
- Install status: not requested, pending enrollment, enrolled (with liveness), or retired, as fleet-cmdb reports it; a link to the host's page in fleet-cmdb.
- Match a host by the id the console stored at pre-registration (ADR 0015). Hosts enrolled by hand have no stored id: decide with the owner whether to match them by hostname, read-only.
- Reads are not audited in fleet-cmdb; stay well under its 120 reads a minute per credential (cache per refresh, not per page view).

## Acceptance criteria

- [ ] An instance's page shows the agent's install status, read on the worker with hosts:read only, and links to the host's page in fleet-cmdb.
- [ ] No CIS or vulnerability scores or counts are shown, and compliance:read is not requested.
- [ ] fleet-cmdb out of reach, or a host the console can't match, shows a clear state instead of stale or missing data.
