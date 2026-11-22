# P1-RUNS: runs, the worker and live logs

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.1, NFR-2).

## Context

[ADR 0003](../../decisions/0003-web-and-worker-split.md). Plan and approval screen: [Run](../../mockups/console/run.html).

## Scope

- `Run` model and states from FR-S.1; one Solid Queue job class per job type with a parameter schema.
- The worker container runs the same image with `bin/jobs`; Terraform, Packer, Ansible and restic installed at pinned versions.
- Log streaming with Turbo Streams; logs kept in the database or a file store.
- One `apply` at a time on the Terraform root (advisory lock), Terraform's state lock as backstop.

## Acceptance criteria

- [ ] Only the listed job types exist, and a parameter that fails its schema is refused before the job is queued.
- [ ] A worker restart ends a running run as failed with the reason `interrupted`, and secret values are masked in logs (spec).
