# P0-STATE-SPLIT: One Terraform root and state per project

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.7, FR-0.4, AC-0.4).

## Context

[ADR 0010](../../decisions/0010-one-terraform-root-per-project.md). Today one root, `tf-config/`, holds every VM. The projects are homealert (`security`), fleet (`fleet`, `sandbox`), shadetree (`shadetree`, `stg-shadetree`) and platform (`lb`).

## Scope

- Create `tf-config/projects/<project>/` for each project with `backend.tf` (bucket `tf-state-hostilecity`, prefix `projects/<project>`), `providers.tf`, `variables.tf` and the shared vSphere lookups (or a small module for them).
- Move each VM and its DNS record into its project's root as an `instance_<name>.tf` calling `modules/vm` with `moved` blocks where the address changes. `sandbox` moves with its existing module call.
- Do the state move with `tf-config/bin/split-state.sh` (dry run by default, `--apply` to push), documented in the README's "Split the state per project":
  1. Init every root, pull every state, and back them all up outside the repository; refuse if a project's state is not empty.
  2. `terraform state mv -state=old.tfstate -state-out=<project>.tfstate <from> <to>` on local copies, renaming addresses to the vm module's; drop the old root's vSphere data sources.
  3. Push the project states, then the old root's; plan every root.
- Shared vSphere lookups are `tf-config/modules/placement`; cloud-init rendering is `tf-config/modules/cloud-init`. The spike VMs move to the platform project.
- Until P0-APP-CONFIG-OUT, the old `tf-config/` root keeps the Shadetree SES and email resources and nothing else.
- `README.md` Terraform commands change to `tf-config/bin/tf <project> …`, which adds the shared `terraform.tfvars`.

## Acceptance criteria

- [ ] Every project root plans with no changes, and the old root holds no VM or VM DNS record (AC-0.4)
- [ ] The runbook was followed as written, and the state backups are kept outside the repository
