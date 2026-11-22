# P2-REQUEST: request a VM

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.2, AC-2.1).

## Context

[ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md). Screen: [Request a VM](../../mockups/console/request.html).

## Scope

- Validate the name as a hostname, unique, not in DNS.
- Before apply, pre-register in fleet-cmdb; pass the token as a sensitive variable into the module's user data.
- Image choice: the default image; a manual template until Phase 3.

## Acceptance criteria

- [ ] Requesting a VM yields a plan of one VM and one DNS record, and after approval a running VM (AC-2.1).
- [ ] The fleet-cmdb token reaches the VM only through user data, and the instance shows Agent online or Enrollment failed with a re-issue action.
