# P0-STATE-SPLIT: One Terraform root and state per project

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.7, FR-0.4, AC-0.4).

## Context

[ADR 0010](../../decisions/0010-one-terraform-root-per-project.md). Today one root, `tf-config/`, holds every VM. The projects are homealert (`security`), fleet (`fleet`, `sandbox`), shadetree (`shadetree`, `stg-shadetree`) and platform (`lb`).

## Scope

- Create `tf-config/projects/<project>/` for each project with `backend.tf` (bucket `tf-state-hostilecity`, prefix `projects/<project>`), `providers.tf`, `variables.tf` and the shared vSphere lookups (or a small module for them).
- Move each VM and its DNS record into its project's root as an `instance_<name>.tf` calling `modules/vm` with `moved` blocks where the address changes. `sandbox` moves with its existing module call.
- Do the state move in a documented, repeatable script or runbook (`docs/runbooks/split-state.md`):
  1. Back up the old state: `terraform -chdir=tf-config state pull > backup-<date>.tfstate`.
  2. For each project: `init` the new root, `state pull` both, `terraform state mv -state=old.tfstate -state-out=new.tfstate <from> <to>`, `state push` both (new first).
  3. Plan every root.
- Until P0-APP-CONFIG-OUT, the old `tf-config/` root keeps the Shadetree SES and email resources and nothing else.
- `README.md` Terraform commands change to `terraform -chdir=tf-config/projects/<project> …`.

## Acceptance criteria

- [ ] Every project root plans with no changes, and the old root holds no VM or VM DNS record (AC-0.4)
- [ ] The runbook was followed as written, and the state backups are kept outside the repository
