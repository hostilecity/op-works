# P3-GATES: scan and test-boot gates

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.2, AC-3.2).

## Context

[ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)

## Scope

- Score and vulnerability data come from fleet-cmdb through its operator API.
- Gate thresholds are settings: minimum score, no new failures, no new high-severity findings against the current default.

## Acceptance criteria

- [ ] A build that fails any gate is marked failed with the gate named in the alert, and the default is unchanged (AC-3.2).
- [ ] The throwaway VM and its fleet-cmdb host are removed whatever the result.
