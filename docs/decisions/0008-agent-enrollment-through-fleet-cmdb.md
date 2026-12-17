# ADR 0008: Agent enrollment with a fleet-cmdb pre-registration token

- Status: Proposed; amended by [ADR 0015](0015-console-uses-fleet-cmdb-operator-api.md) (the console pre-registers through fleet-cmdb's operator API, 2026-12-05); amended by FLEET-AGENT-SERVICE (2026-12-17, below, for the owner's approval): enrollment moves to the worker's Ansible run, and the agent is a service added and removed at any time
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
- **Amended (2026-12-05, [ADR 0015](0015-console-uses-fleet-cmdb-operator-api.md)).** fleet-cmdb's operator API exists (its ADR 0033, accepted; fleet-cmdb#349 and #357). The console now pre-registers the host itself: the worker gets the one-time token from fleet-cmdb and seals it on the change, so nothing is pasted, and the token then takes the path above unchanged. Retiring a VM also retires its host in fleet-cmdb when the console pre-registered it. fleet-cmdb audits each write with the console's service credential as actor, and records the credential's last use; reads are not audited (its ADR 0033), so "every use" above is now "every write".

Rejected: dashboard approval on first boot with no token (the installer waits a limited time for the approval, so provisioning would depend on someone watching); a shared enrollment token baked into the image (fleet-cmdb forbids shared credentials).

## Consequences

- One manual step per VM with the agent: pre-register it in fleet-cmdb and paste the token, within 24 hours of the apply. (Until ADR 0015: the worker now pre-registers it.)
- Nothing in fleet-cmdb is on the critical path. The console shows "provisioned with agent" and a link, not live state, until FLEET-API.
- A token that expires before first boot leaves the instance "Enrollment failed" with a re-issue action.

## Amendment: the fleet agent as a service (FLEET-AGENT-SERVICE, 2026-12-17; for the owner's approval)

The owner decided on 2026-12-16 that the fleet agent is a marketplace service like Docker or PostgreSQL, added or removed at any time, with one install path (approved mockups `docs/mockups/console/services-v3-*.html`, PR #285). It is a lightweight reporting tool, so it needs no first-boot install.

- **Enrollment moves from cloud-init to the worker's Ansible run.** `ansible/roles/fleet_agent` installs it: the release pinned in `tf-config/generated/fleet_agent.tfvars` (ADR 0013), downloaded into a new private directory on the VM and checked as fleet-cmdb's `docs/operations/install-agent.md` says ("Install unattended", steps 2 and 3), but against the release keys pinned in op-works (`ansible/roles/fleet_agent/files/release-keys/`, fleet-cmdb's current and next keys as its `docs/releases.md` lists them) rather than a key downloaded at install time. Then `fleet-agent install --token-stdin`.
- **The token.** The worker gets a one-time token from fleet-cmdb when it applies (ADR 0015 as amended) and gives it to the play only through its environment, masked in the run's log first; the role hands it to the installer's stdin from a task with `no_log`. It is never in git, a services file, a log, Activity, guestinfo or a command line, and the console never stores it: there is no sealed token on a change any more, and no approval deadline.
- **At request or later.** Picked at request, the agent is in the request's services file and installs on the first services install after the VM boots (`service_install`); added later, when its services change is applied (`service_apply`). cloud-init no longer enrolls anything: `fleet-enroll.sh.tftpl`, the cloud-init module's `fleet_token` and the request's sealed token go. The test boot's release check (ADR 0014) keeps a verify-only script, `fleet-verify.sh.tftpl`, which installs nothing.
- **A rerun changes nothing.** The role leaves an enrolled agent (its credential file present) as it is, whoever enrolled it (cloud-init before this amendment, or the role); fleet-cmdb's rollouts update it. Its check fails unless `fleet-agent.service` is active.
- **Remove really uninstalls** (owner, 2026-12-16), unlike other services: `fleet-agent uninstall` (its service, binaries, credential and state), then the host is retired in fleet-cmdb (ADR 0015 as amended).
- guestinfo's user data is still redacted after first boot, though it no longer carries a token: anything put in user data later stays unreadable inside the guest.
