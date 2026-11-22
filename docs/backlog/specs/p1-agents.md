# P1-AGENTS: agent state from fleet-cmdb

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3).

## Context

[ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)

## Scope

- Match instances to fleet-cmdb hosts by hostname, then store the fleet-cmdb host id.
- Cache the state; refresh with the drift refresh.

## Acceptance criteria

- [ ] Each existing VM shows its fleet-cmdb state, and one with no agent links to fleet-cmdb's install flow without showing commands.
- [ ] A fleet-cmdb outage shows the state as unknown, not as offline.
