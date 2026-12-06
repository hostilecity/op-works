# ADR 0008: Agent enrollment with a fleet-cmdb pre-registration token

- Status: Proposed
- Decision issue: DEC-08
- Requirements: `FR-0.2`, `FR-1.3`, `FR-2.2`, `FR-3.2`, `AC-0.2`, `AC-1.4`

## Context

fleet-cmdb supports unattended installs by pre-registration: an operator creates the host in the dashboard and gets a single-use token valid for 24 hours, which a cloud-init snippet redeems (fleet-cmdb ADRs 0004 and 0017). Only the dashboard can issue a token today; fleet-cmdb's API has agent endpoints only. The image gates also need CIS results for a test VM.

## Decision

- **The agent is opt-in per VM request.** Opting in requires a fleet-cmdb pre-registration token: the operator pre-registers the host in fleet-cmdb's dashboard and pastes the one-time token into the request. No token, no submission. (Owner decision, 2026-11-22, for the MVP.)
- The token is write-only in the console, passed to the worker as a sensitive Terraform variable at apply time, written only into the VM's cloud-init user data (guestinfo, redacted after first boot), and deleted after the apply. Never in git, a log or a command line.
- First boot runs fleet-cmdb's verified install steps with `--token-stdin`. The image pins the agent release and the release public key.
- The console never shows agent install commands; for existing VMs it links to fleet-cmdb.
- **Later, optional:** a fleet-cmdb operator API (proposed there as its ADR 0033) lets the console pre-register hosts itself and read their state and CIS results. *(2026-12-06: the console reads host state only; CIS results stay in fleet-cmdb, FR-3.2.)* It replaces the pasted token; nothing in the MVP waits for it (FLEET-API).

Rejected: dashboard approval on first boot with no token (the installer waits a limited time for the approval, so provisioning would depend on someone watching); a shared enrollment token baked into the image (fleet-cmdb forbids shared credentials).

## Consequences

- One manual step per VM with the agent: pre-register it in fleet-cmdb and paste the token, within 24 hours of the apply.
- Nothing in fleet-cmdb is on the critical path. The console shows "provisioned with agent" and a link, not live state, until FLEET-API.
- A token that expires before first boot leaves the instance "Enrollment failed" with a re-issue action.
