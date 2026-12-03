# P1-RUNS: runs, the worker and live logs

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.1, NFR-2).

## Context

[ADR 0003](../../decisions/0003-web-and-worker-split.md). Plan and approval screen: [Run](../../mockups/console/run.html).

## Scope

- `Run` model and states from FR-S.1; one Solid Queue job class per job type with a parameter schema.
- The worker container runs the same image with `bin/jobs`; Terraform, Packer, Ansible and restic installed at pinned versions.
- Log streaming with Turbo Streams; logs kept in the database or a file store.
- One `apply` at a time on the Terraform root (advisory lock), Terraform's state lock as backstop.

## Notes from the build

- `Runs.start!` is the only way to start a run: it checks the job type and its parameters (`Runs::Parameters`: projects, names, choices and run references, no free text) and creates the run, or raises `Runs::Refused` with nothing queued. The job is queued after the run commits.
- Each job type is its own Solid Queue job (`app/jobs/runs/*_job.rb`, base `RunJob`) declaring its parameters and the issue that implements it (`arrives_in`). Until that issue lands, `start!` refuses the type, so this issue ships the framework and no job type does work yet. The database also refuses an unlisted job type.
- The worker runs tools through `Runs::Command`: an argv array (never a shell), an allowlist of tools, an empty environment plus what the job injects, and a hard timeout. `RunLog` masks every injected secret value (multi-line values line by line) before a line is stored or streamed, and an unexpected exception logs its class only.
- Interrupted runs: a running run beats every 15 seconds. `Runs.recover_interrupted!` ends a run with no beat for 90 seconds as failed (`interrupted`). It runs when the worker starts and every minute, so a deploy that overlaps two workers doesn't end the old worker's live run.
- One apply per Terraform root: `ApplyJob` has a Solid Queue concurrency limit per project, and `Runs::TerraformLock` (a PostgreSQL advisory lock) guards inside the worker. P2-APPROVE-APPLY wraps the apply in it.
- Live logs and states stream over Action Cable at `/cable`. `ApplicationCable::Connection` accepts only a live session of an allowlisted operator, and pages subscribe to signed Turbo stream names.
- Tools in the image: Terraform 1.17.3 and Packer 1.16.3 from HashiCorp's apt repository (the key is checked against the fingerprint published after the 10 September 2026 rotation), restic 0.18.0 from Debian trixie, and ansible-core 2.22.1 in a virtualenv. The build checks each version, and CI runs each tool in the worker container.
- Activity's Runs tab lists the newest 50; filters arrive with P1-OVERVIEW. Starting, cancelling and approving runs from the web arrive with the features that need them.

## Acceptance criteria

- [ ] Only the listed job types exist, and a parameter that fails its schema is refused before the job is queued.
- [ ] A worker restart ends a running run as failed with the reason `interrupted`, and secret values are masked in logs (spec).
