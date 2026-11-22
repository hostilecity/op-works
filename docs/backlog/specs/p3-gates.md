# P3-GATES: scan and test-boot gates

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.2, AC-3.2).

## Context

[ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)

## Scope

- The automatic gates are: boots, cloud-init completes, the root filesystem grows to the test disk size, and the pinned agent release downloads and passes its signature and checksum check (without enrolling).
- Hardening score and vulnerabilities: in the MVP the image page links the operator to fleet-cmdb to check before approving promotion; with the optional [FLEET-API](fleet-api.md) they become automatic gates.
- When FLEET-API exists, thresholds are settings: minimum score, no new failures, no new high-severity findings against the current default.

## Acceptance criteria

- [ ] A build that fails any gate is marked failed with the gate named in the alert, and the default is unchanged (AC-3.2).
- [ ] The throwaway VM and its fleet-cmdb host are removed whatever the result.
