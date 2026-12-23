# P2-REQUEST: request a VM

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.2, AC-2.1).

## Context

[ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md), [ADR 0015](../../decisions/0015-console-uses-fleet-cmdb-operator-api.md). Screen: [Request a VM](../../mockups/console/request.html).

## Scope

- Validate the name as a hostname, unique. The worker refuses one whose DNS name has a record in Cloudflare already.
- The fleet agent is opt-in. Opting in makes the worker pre-register the host in fleet-cmdb through its operator API before the pull request opens (ADR 0015, owner 2026-12-05); it replaced the pasted "fleet-cmdb token" field. Opting in needs the fleet-cmdb integration set up.
- The token is stored encrypted until the apply, passed to the worker as a sensitive Terraform variable (for example `TF_VAR_fleet_tokens` as JSON keyed by instance name), and deleted after the apply. The generated instance file references `var.fleet_tokens["<name>"]`, never the value. Because the `vm` module ignores later `extra_config` changes, later applies without the token show no diff.
- If the token has expired before approval, the console asks fleet-cmdb for a new one (merged change) or the request is made again (unmerged change).
- Image choice: the default image; a manual template until Phase 3.

## Acceptance criteria

- [ ] Requesting a VM yields a plan of one VM and one DNS record, and after approval a running VM (AC-2.1).
- [ ] With the agent opted in, the console pre-registers the host and gets its token itself, and the token appears only in the VM's user data: never in git, the plan, logs or the browser (ADR 0015).
- [ ] A request without the agent provisions a VM with no agent and no fleet-cmdb host.

## Notes from implementation

- **Owner decisions (2026-12-04).**
  - **Image.** New VMs are created from the Packer OVA on the worker's volume, named in `console.yml` (`default_image.ovf_path`, under `/rails/storage`). Each generated file keeps that path as a literal, so a new default changes no existing VM. Requests are refused until it's set.
  - **Environment** was dropped from the form: the project says where a VM goes.
- **The form** (`VmRequest`, mockup `request.html`) takes a name, project, a size from the catalog or a custom one, an optional bigger disk, and the fleet agent. "Check" shows the capacity check without requesting anything. Past 80% needs a "go ahead" box; over a total, or with no totals, the request is refused with the numbers (P2-SIZES).
- **Requests are create-only.** Two at once are serialised and checked again under a lock, and the propose run refuses a requested file that's already on main. The DNS check has a 3-second budget.
- **Name checks:** a hostname as `modules/vm` validates it, not reserved, not a current instance, not in an open change. The form never looks the name up in DNS: a resolver may remember "no such name" after the record is made. Before it pushes, the worker asks Cloudflare's API whether the zone has a record of the name, and refuses one that does (`Runs::ProposeJob#refuse_recorded_name!`).
- **The generated file** for a requested VM calls `modules/cloud-init` (admin user, SSH keys, fleet agent version and address) and gives the VM its guestinfo. The variables `modules/cloud-init` needs are now declared in every project's `variables.tf`, as platform's already were, with their values in `shared.tfvars` (ADR 0012).
- **Pre-registration (ADR 0015, 2026-12-05).** It replaced the pasted token:
  - Opting in needs the fleet-cmdb integration and `fleet_cmdb_dashboard_url` in `config/console.yml`, which the public-name guard needs (R107-N3). *(Owner, 2026-12-17: the integration alone, whose required "Public dashboard address" the guard reads.)*
  - With the agent, `ChangeRequest.propose!` starts a `fleet_preregister` run instead of the propose run (`fleet_state` registering). The worker calls fleet-cmdb's `POST /hosts` (name and hostname: the VM's name; a description naming the change), seals the token on the change with `CredentialBox`, masks it in the log, then starts the propose run in the same transaction.
  - `409 host_exists` asks for a new token for that host (`POST /hosts/:id/enrollment_token`). fleet-cmdb gives one only for a pending host the console pre-registered that never enrolled, so a retry after a lost answer, or a name requested again after a rejected request, reuses the host. Any other host (`404`, `409 host_enrolled`) fails the change with what to do: retire it in fleet-cmdb, or pick another name. For a merged change whose VM was created and enrolled before its apply stopped, `host_enrolled` says the VM needs nothing more.
  - **Never another change's host (review R107-B2, R107-S1).** A new token undoes the old one, so the job reuses a host only when it is this change's own (`fleet_host_id`) or no other request change holds it: open, merged, or still holding a sealed token (`ChangeRequest.holding`; a change whose apply stopped around the merge keeps its token for Plan again). The form's name check and `name_in_use?` use the same rule. If the holder's VM was retired since but its host wasn't, the refusal names that retire change and its "Retire in fleet-cmdb again" (R107-S2). "Pre-register again" on a change that isn't merged first checks, under the request lock, that no instance or other pending change in any project has the name (the pending index is per file, so per project).
  - `503 overloaded` and `429` are tried once more after a `Retry-After` of up to 15 seconds. 401, a missing scope, `too_many_pending_hosts`, or fleet-cmdb out of reach fail the change before any pull request, with the reason on the change's page (`fleet_state` register_failed) and "Pre-register again". A worker stopping under the run does the same.
  - The change's page has a fleet-cmdb card: the state, the host id with a link into fleet-cmdb, and the run. After an apply it says the VM has the token; after a reject or a failure, that the host stays pending in fleet-cmdb, counting toward the cap, until retired there or the name is requested again.
  - "Get a new token and plan again" replaced "Replace the token" for a merged change whose token expired or whose apply failed: the worker asks fleet-cmdb again, then main is planned again.
  - A rejected request's pending host stays in fleet-cmdb, to retire there (owner, 2026-12-05). Requesting the name again reuses it.
- **The token**, with the agent opted in:
  - It's sealed to the worker with `CredentialBox`, bound to the change, and never reaches the browser. (Until ADR 0015 the operator pasted it in a write-only field.)
  - The file declares a sensitive variable for it (`fleet_token_<name>`, hyphens as underscores). That's a per-instance variable in the generated file, like the console VM's, rather than a shared `fleet_tokens` map, so no hand-written file needs changing.
  - Only the propose and apply runs get it, as `TF_VAR_fleet_token_<name>`, masked in their logs. Both plans see it, so their fingerprints match.
  - It's forgotten once applied or rejected.
  - Approval closes an hour before the token stops working: 23 hours after it was saved, or an hour before the expiry fleet-cmdb gave (`token_expires_at`), whichever comes first (review R107-6). The hourly refresh forgets tokens past either.
  - An unmerged change with an expired token is rejected and requested again. A merged one can't be rejected, because its file is on main and a later apply would create the VM unenrolled. Instead, "Get a new token and plan again" has the worker ask fleet-cmdb for a new one and plans main again.
  - A propose or apply run never plans a requested VM without its token.
  - A failed change forgets its token unless Plan again can still use it, and the hourly refresh removes every token past its lifetime.
  - `modules/cloud-init` refuses a token without `fleet_agent_version`, so a VM is never silently created unenrolled.
- **Without the agent**, `fleet_token = null`, so cloud-init doesn't enroll and no fleet-cmdb host is involved.
