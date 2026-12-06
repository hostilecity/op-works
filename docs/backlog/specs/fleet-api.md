# FLEET-API: fleet-cmdb operator API for pre-registration and host state

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3).

## Context

Only fleet-cmdb's dashboard can issue enrollment tokens today, and its API has agent endpoints only. [ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md). This issue tracks work that happens in the fleet-cmdb repository.

## Scope

- Open the matching issue, spec and ADR in fleet-cmdb; this repository does not decide fleet-cmdb's design.
- Needed calls: pre-register (name, hostname, tags) returning a single-use token; get host (enrollment state, liveness, agent version, machine ID); get CIS results summary for a host; retire a host.
- One revocable, scoped service credential; every use audited in fleet-cmdb with the console as actor.
- **Optional, after the MVP** (owner, 2026-11-22). Nothing waited for it: the MVP used a pasted pre-registration token ([ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)).

## Done in fleet-cmdb

- **Decided:** fleet-cmdb's [ADR 0033](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0033-operator-api.md), accepted by the owner on 2026-12-04 (proposed in hostilecity/fleet-cmdb#279).
- **Built and merged:** [fleet-cmdb#349](https://github.com/hostilecity/fleet-cmdb/pull/349), service credentials and the `/api/operator/v1` boundary (OP-CREDS), and [fleet-cmdb#357](https://github.com/hostilecity/fleet-cmdb/pull/357), pre-register, read, re-enroll and retire hosts (OP-HOSTS), both 2026-12-05. The CIS-aligned summary (OP-COMPLIANCE) followed in fleet-cmdb#360. The contract is fleet-cmdb's [`docs/api/operator/`](https://github.com/hostilecity/fleet-cmdb/tree/main/docs/api/operator).
- **How it differs from the scope above:** fleet-cmdb's scopes are finer than "those four things". There are five: `hosts:preregister`, `hosts:read`, `compliance:read`, `hosts:reenroll` and `hosts:retire`. Writes act only on hosts the credential's lineage pre-registered (any other host is `404`). Audit covers writes only, plus the credential's last use; reads are not audited. Expiry is chosen per credential (90 days, 1 year or never), and "Replace" rotates one while keeping its hosts.

## Used by the console (owner, 2026-12-05)

[ADR 0015](../../decisions/0015-console-uses-fleet-cmdb-operator-api.md). The worker's two new job types, `fleet_preregister` and `fleet_retire`, use the fleet-cmdb integration's service credential, sealed to the worker. Requesting a VM with the agent pre-registers its host, which replaces the pasted token (P2-REQUEST), and an applied retire retires the host the console pre-registered (P2-RESIZE-RETIRE). The credential holds `hosts:read`, `hosts:preregister` and `hosts:retire` only; P3-GATES adds `compliance:read` when it reads CIS results. The connection test checks that it holds those three and not `hosts:reenroll`.
- **Acceptance (owner, 2026-12-05):** the criterion's rewording is accepted: #15 closes with pre-register, read and retire. Showing each instance's agent install status, with a link to its host (no compliance scores, owner 2026-12-06), is [#109](https://github.com/hostilecity/op-works/issues/109) ([FLEET-STATE](fleet-state.md)).

## Acceptance criteria

- [x] The work is specified, decided (ADR) and merged in fleet-cmdb under that repository's rules, and this issue links it.
- [x] The console's service credential can do only what the console uses: its scopes are fixed by fleet-cmdb when it issues the credential, and the console's connection test checks them (ADR 0015).
