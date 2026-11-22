# P1-AGENTS: agent state from fleet-cmdb

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3).

## Context

[ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)

## Scope

- Each instance shows whether it was provisioned with the fleet agent, and a link to the host in fleet-cmdb by hostname.
- No live enrollment state or liveness in the MVP; that needs the optional [FLEET-API](fleet-api.md).
- For an instance without the agent, link to fleet-cmdb's own install guide; never show install commands.

## Acceptance criteria

- [ ] Each instance shows agent opted in or not, and links to its host in fleet-cmdb; the console shows no install commands.
- [ ] The link uses the host's hostname, so it works for VMs enrolled before the console existed.
