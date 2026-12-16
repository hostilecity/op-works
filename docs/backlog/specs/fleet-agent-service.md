# FLEET-AGENT-SERVICE: the fleet agent as an ordinary service, added and removed after creation

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3, FR-1.5, FR-4.1). Decisions: [ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md), [ADR 0013](../../decisions/0013-console-owned-settings-file.md), [ADR 0015](../../decisions/0015-console-uses-fleet-cmdb-operator-api.md), [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md). Mockups: [`services-v3-marketplace.html`](../../mockups/console/services-v3-marketplace.html), [`services-v3-remove.html`](../../mockups/console/services-v3-remove.html) (install, remove, installed and not offered), [`services-v3-request.html`](../../mockups/console/services-v3-request.html) (at request).

The owner's idea (2026-12-16): the fleet agent is a card in the marketplace like Docker or PostgreSQL, added or removed at any time, instead of a choice made only when the VM is requested.

## Today

The agent is installed only at first boot: cloud-init redeems a one-time token from fleet-cmdb (ADR 0008, amended by ADR 0015 so the worker pre-registers the host). `ansible/roles/fleet_agent` has only `meta/console.yml`, with `installed_by: cloud-init` and no tasks; a VM without the agent can't get it from the console.

## What it needs

- **An Ansible install path.** `fleet_agent` gets tasks and `installed_by: ansible`. On apply, the worker pre-registers the host through fleet-cmdb's operator API and gets a one-time enrollment token, as the request flow does (ADR 0015); it passes the token to the play through the environment, never in git, a services file, a log or a command line. The role downloads the pinned release (`fleet_agent_version` in `tf-config/generated/fleet_agent.tfvars`, ADR 0013), verifies its signature against the pinned public key, installs it and enrolls with `--token-stdin`. A rerun on an enrolled host changes nothing.
- **Remove really uninstalls** (owner, 2026-12-16), unlike other services, which keep "stop managing" for now. The role gets an uninstall path (stop and disable the agent's service, remove its package, files and enrollment), and the worker then retires the host through fleet-cmdb's operator API (`hosts:retire`, as retiring a VM does, FLEET-API). The confirm dialog says the host is retired in fleet-cmdb and asks for the VM's name. fleet-cmdb only lets the console retire hosts its credential pre-registered (any other is a `404`), so for an agent enrolled before the console the run uninstalls, then says to retire the host in fleet-cmdb by hand.
- **Image-family gate (ADR 0020).** Not offered on a VM whose image family has no supporting agent release; the card says why ("No agent release supports Ubuntu 26.04 yet").
- **Egress.** In protected and private tenants the agent needs outbound to raw.githubusercontent.com (its release) and the agent API (per ADR 0024, in PR #279). The card shows this as one line, and install says to add the rules first.
- **At request** the fleet agent is a card in Request VM's Services step ([SERVICES-MARKETPLACE](services-marketplace.md)). Two ways to install it then, for the owner to choose:
  - **A. The same Ansible path as adding later (recommended).** The request's change lists `fleet_agent` in the services file, and the first apply installs and enrolls it after Terraform creates the VM. One install path and one token flow to build and test, the token never goes into guestinfo, and a failed enrollment is a service install with Retry like any other. Cost: the agent arrives a few minutes after first boot, not during it, and the tenant's egress rules must be in place before the apply.
  - **B. Keep cloud-init first-boot enrollment (ADR 0008) at request,** Ansible only for adding later. The agent reports from first boot, but there are two install paths, the token still passes through guestinfo, and the role must recognise an agent cloud-init installed.
- No tab: the installed card shows "Online in fleet-cmdb" (from the operator API) and links to the host there.

## ADRs to amend (for the owner)

- ADR 0008: the agent can be added later by Ansible, with a token the worker gets per apply; Remove uninstalls it and retires the host; at request, option A (Ansible, replacing cloud-init enrollment) or B (cloud-init kept).
- ADR 0009: `fleet_agent` becomes an Ansible role with install and uninstall tasks; a catalog entry may carry an image-family gate; Remove may mean uninstall for a role that declares it (only `fleet_agent` for now), "stop managing" otherwise.
