# P1-IMPORT: import the six existing VMs as instances

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.2, AC-1.1).

## Context

[ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md). Screen: [Instances](../../mockups/console/instances.html).

## Scope

- In each project's root (after [P0-STATE-SPLIT](p0-state-split.md)), generate `instance_<name>.tf` for security (homealert), fleet (fleet), shadetree and stg-shadetree (shadetree), lb (platform; DNS name `lb`), with `moved` blocks (sandbox moved in P0); delete the copied blocks and their `dns.tf` records.
- Answer OQ-5 (actual OS on each VM) and record it on the instance.
- A `plan` run type refreshes observed state.

## Notes from the build

- **The moves.** The six VMs already moved into `instance_<name>.tf` files calling `modules/vm`, by `terraform state mv`, in P0-STATE-SPLIT (FR-0.4). No `moved` blocks remain. This issue adds the console's side.
- **The plan job (moved here from P1-DRIFT).** It clones `main` with the GitHub integration's token, sent as an HTTP header in git's environment. It runs `terraform init`, then `plan -detailed-exitcode -out` and `show -json`, in `tf-config/projects/<project>`.
  - vSphere and Cloudflare credentials go in as `TF_VAR_*`, and the state bucket's key as `GOOGLE_CREDENTIALS`, all in the environment only and masked in the log.
  - The plan's JSON goes to a file, never the log (`Runs::Command` `stdout_to:`).
  - The refreshed prior state is what vSphere reports. `Runs::InstanceSync` records each vm module call and state entry as an `Instance` (power state, CPUs, memory, disk, IP, DNS name, declared guest ID, what the plan would do to it), and keeps the plan's summary on the run. The workspace is deleted afterwards.
  - Plain variable values come from git (ADR 0012): `tf-config/shared.tfvars` and each project's `terraform.auto.tfvars`. Until the owner commits them, the plan fails with Terraform's missing-variable message.
- **The Instances page** follows the updated mockup (#75): state, size, address (DNS name and IP), the OS, a protected chip and the observed time. Refresh starts a plan for each project, or for the chosen one, unless that project is already planning. Image, services, backup and agent show a dash until their phases.
- **OQ-5.** All six run Debian 13, recorded on each instance its first plan finds (`imported_os` in `config/console.yml`). They declare `debian11_64Guest`, the closest ID this ESXi host offers.
- **After the review (#76):**
  - The worker always verifies the ESXi host's certificate: against the integration's pin, which is checked before Terraform runs and given to it as its only trust root, or else the system's CAs.
  - Credential-bound variables can't be set from git. Terraform runs with an empty HOME and no CLI configuration.
  - `init` is serialised on the shared plugin cache. The plan doesn't take the state lock, since it saves nothing.
  - The plan JSON is deleted once read, and finished runs' workspaces are swept when the worker starts.
  - `for_each` and `count` vm calls list one instance per key. The OS is set only on the six VMs named in `config/console.yml`. The page reloads when a plan ends.
- **Not built yet:** the mockup's filter bar arrives with P1-OVERVIEW's filters, and the name links with an instance page in P1-DRIFT.
- **Protection.** It is set with `bin/rails instances:protect PROJECT=… NAME=…` (and `unprotect`), audited, until the page offers it behind a second factor. The console's own VM is protected when first seen. Plans that destroy a protected instance are refused once plans are reviewed (P2-APPROVE-APPLY).

## Acceptance criteria

- [ ] Each move is a pull request whose `terraform plan` shows no changes (AC-1.1).
- [ ] The Instances page lists all six with observed state from vSphere, and protected instances are marked.
