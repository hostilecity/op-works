# P2-REQUEST: request a VM

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.2, AC-2.1).

## Context

[ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md). Screen: [Request a VM](../../mockups/console/request.html).

## Scope

- Validate the name as a hostname, unique, not in DNS.
- The fleet agent is opt-in. Opting in shows a required, write-only "fleet-cmdb token" field: the operator pre-registers the host in fleet-cmdb's dashboard and pastes the one-time token. The form explains that it works once and expires 24 hours after it was issued.
- The token is stored encrypted until the apply, passed to the worker as a sensitive Terraform variable (for example `TF_VAR_fleet_tokens` as JSON keyed by instance name), and deleted after the apply. The generated instance file references `var.fleet_tokens["<name>"]`, never the value. Because the `vm` module ignores later `extra_config` changes, later applies without the token show no diff.
- If the token has expired before approval, the request asks for a new one.
- Image choice: the default image; a manual template until Phase 3.

## Acceptance criteria

- [ ] Requesting a VM yields a plan of one VM and one DNS record, and after approval a running VM (AC-2.1).
- [ ] With the agent opted in, the request cannot be submitted without a token, and the token appears only in the VM's user data: never in git, the plan, logs or the browser after saving.
- [ ] A request without the agent provisions a VM with no agent and no fleet-cmdb host.
