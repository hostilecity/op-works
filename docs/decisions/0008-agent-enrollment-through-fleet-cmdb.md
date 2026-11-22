# ADR 0008: Agent enrollment through a fleet-cmdb operator API

- Status: Proposed
- Decision issue: DEC-08
- Requirements: `FR-0.2`, `FR-1.3`, `FR-2.2`, `FR-3.2`, `AC-0.2`, `AC-1.4`

## Context

fleet-cmdb supports unattended installs by pre-registration: an operator creates the host in the dashboard and gets a single-use token valid for 24 hours, which a cloud-init snippet redeems (fleet-cmdb ADRs 0004 and 0017). Only the dashboard can issue a token today; fleet-cmdb's API has agent endpoints only. The image gates also need CIS results for a test VM.

## Decision

- fleet-cmdb gains a small operator API, specified and decided in fleet-cmdb under its own rules: one scoped service credential that can pre-register a host, read host state and CIS results, and retire a host, each use audited there.
- When an apply creates a VM, the worker pre-registers it and passes the token only in cloud-init user data (guestinfo), never in git, a log or a command line.
- First boot runs fleet-cmdb's verified install steps with `--token-stdin`. The image pins the agent release and the release public key.
- The console never shows agent install commands; for existing VMs it links to fleet-cmdb.

Rejected: dashboard approval for each new VM (a manual step on every request); a shared enrollment token baked into the image (fleet-cmdb forbids shared credentials).

## Consequences

- Work in fleet-cmdb is on the critical path for Phase 1's agent view and Phase 2's requests (`FLEET-API` in the backlog).
- A token that expires before first boot leaves the instance "Enrollment failed" with a re-issue action.
