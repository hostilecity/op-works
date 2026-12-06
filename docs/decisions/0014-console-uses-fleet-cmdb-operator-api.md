# ADR 0014: The console pre-registers and retires fleet-cmdb hosts through its operator API

- Status: Proposed
- Decision issue: #15 (FLEET-API)
- Requirements: `FR-1.3`, `FR-2.2`, `FR-2.3`, `FR-S.1`, `FR-S.5`, `NFR-1`
- Amends: [ADR 0008](0008-agent-enrollment-through-fleet-cmdb.md) (the pasted token) and [ADR 0003](0003-web-and-worker-split.md) (two job types)

## Context

ADR 0008 made the operator pre-register each new VM's host in fleet-cmdb's dashboard and paste its one-time token into Request a VM, and retire the host there by hand when the console retires the VM. It left a fleet-cmdb operator API as a later, optional step. fleet-cmdb has built that API: its [ADR 0033](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0033-operator-api.md), accepted 2026-12-04, with service credentials and the `/api/operator/v1` boundary ([fleet-cmdb#349](https://github.com/hostilecity/fleet-cmdb/pull/349)) and pre-register, read, re-enroll and retire ([fleet-cmdb#357](https://github.com/hostilecity/fleet-cmdb/pull/357)), merged 2026-12-05. Its contract is fleet-cmdb's `docs/api/operator/`.

The owner decided on 2026-12-05 that the console uses it for two things: requesting a VM pre-registers its host, replacing the pasted token; and retiring a VM retires its host. The service credential lives only in the worker, as ADR 0003 has it for provider credentials.

## Decision

- **Two job types.** `fleet_preregister` and `fleet_retire` join the worker's catalog (ADR 0003). Each takes two typed parameters, a project and a change request of the matching kind (a request; an applied retire), and nothing else. They run on the worker, which alone opens the credential.
- **The credential.** It is the fleet-cmdb integration's service credential (Settings, Integrations, P1-INTEGRATIONS): sealed to the worker (CredentialBox), opened only there, masked in every log. Its address is the integration's: fleet-cmdb's private agent hostname, never the public dashboard name, as fleet-cmdb serves the operator API there alone. It holds `hosts:read`, `hosts:preregister` and `hosts:retire`, and not `hosts:reenroll`; the connection test checks all four without writing anything. `compliance:read` is added when P3-GATES uses it.
- **Pre-register.** A request with the fleet agent starts `fleet_preregister` instead of its propose run. The worker calls `POST /hosts` with the VM's name as name and hostname, seals the one-time token on the change (never stored in clear), masks it in the log, and starts the propose run. From there the token takes ADR 0008's path unchanged: a sensitive Terraform variable for the propose and apply runs only, written only into the VM's user data, forgotten after the apply. Approval still closes 23 hours after the token was saved.
- **Retries are safe.** If fleet-cmdb answers `409 host_exists`, the job asks for a new token for that host (`POST /hosts/:id/enrollment_token`). fleet-cmdb gives one only for a pending host the console pre-registered that has never enrolled, and earlier tokens for it stop working; any other host is refused (`404`, or `409 host_enrolled`) and the change says to retire it in fleet-cmdb or pick another name. The same path gives a merged change a new token when its token expired ("Get a new token and plan again" replaces the pasted replacement). A `503 overloaded` or `429` is tried once more after a short `Retry-After`.
- **Retire.** Retiring still needs the operator to type the name, a plan, and an approval with a second factor. Once the apply has destroyed the VM, the apply starts `fleet_retire`, which finds the host by hostname (`GET /hosts?hostname=`) and retires the console's own host with that hostname in the body. A host the console didn't pre-register (enrolled by hand, with a pasted token, or by another credential) is left to the operator: the change's page says so and links to the host in fleet-cmdb. fleet-cmdb would refuse it anyway (`404`).
- **Failures don't touch the VM change.** The change records where its fleet-cmdb host stands (`fleet_state`, with a note in words). A failed pre-registration fails the change before any pull request, with "Pre-register again"; a failed retire leaves the retire applied, with "Retire in fleet-cmdb again". Neither leaves anything half-done in git or vSphere.
- **Audit.** fleet-cmdb audits every write with the service credential as actor, and records the credential's last use (its ADR 0033: writes only, reads not audited). The console audits the runs, as for every job type; it keeps no second copy of fleet-cmdb's audit.

Rejected:
- **The credential and address in the worker's environment.** The worker's environment holds only the key that opens sealed credentials (`config/deploy.yml`, ADR 0003); provider credentials are sealed in the database, testable and replaceable from Settings. A second way for one provider would split where credentials live.
- **Pre-registering at apply time,** with no token stored at all: a plan's fingerprint covers the token in the VM's user data, so the pull request's plan and the apply's would differ, and every approval would fail.
- **Retiring before the apply:** a failed or re-planned apply would leave a running VM whose agent was revoked.
- **Retiring by the host id the request stored:** a lookup by hostname also covers VMs requested before this ADR, and a host whose credential was replaced; fleet-cmdb still checks that the host is the console's.

## Consequences

- Requesting a VM with the agent needs no dashboard step and no paste; it needs the fleet-cmdb integration set up first, and the form says so.
- A rejected or abandoned request leaves its pending host in fleet-cmdb. It counts toward the credential's cap of never-enrolled pending hosts (25 by default) until it is retired there or the same name is requested again, which reuses it.
- When the credential expires or is replaced in fleet-cmdb, both job types fail with that reason until the new one is saved in Settings.
- FR-1.3's live enrollment state and P3-GATES' CIS results can use the same credential later, with `compliance:read` added for the gates.
