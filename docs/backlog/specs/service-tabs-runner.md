# SERVICE-TABS-RUNNER: a GitHub runner tab with status, current job and last jobs

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2). Runbook: [`runner-vms.md`](../../runbooks/runner-vms.md). Mockup: [`services-v3-runner.html`](../../mockups/console/services-v3-runner.html), drawn for the runner VM in its own public tenant `runner` (owner's decision).

## What it shows, and where it comes from

- **From the VM** (`runner_read`, over SSH, every 5 minutes and by Refresh): the service's state (the one `actions.runner.*` unit systemd has), whether a job runs (a `Runner.Worker` under the service's own `Runner.Listener`, `ansible/roles/github_runner/files/runner_job.sh`) and for how long, the current job's name from the runner's own `Running job:` journal lines (only the service's main process's, `_PID`), whether `.runner` is a regular file (registered), the version, and the work folder's size against the role's disk limit. No file's content is read from the runner's folder, which jobs can write; the repository and labels shown are main's.
- **From GitHub** (the GitHub integration's existing Actions read; no Administration permission): the repository's recent workflow runs and their jobs, kept where `runner_name` matches. Each links to GitHub.
- Status: Online (service active, idle), Busy (a job runs), Offline (service not active, or the VM unreachable, saying which).

- **Activity** (owner, 2026-12-17, FR-1.4): reads stay every 5 minutes, but those the schedule starts are left out of Activity, Overview and a tenant's runs while queued, running or once succeeded; a failed or cancelled one is listed, a read someone started with Refresh is listed like any run, and the tab links its latest read ("read by run #n"). PostgreSQL's hourly `postgres_read` follows the same rule (`Run.listed`). Every run is kept: a retention period for these runs would be a separate owner decision.

## Actions

- **Restart runner** (on the Runner card; no Actions card, and Refresh is the tab's own): a worker run, confirmed and audited, that waits for the current job to end (up to a timeout, then fails with Retry) and restarts the service. It never cuts a running job.
- **Refresh:** read-only.
- Changing labels or the repository stays as the runbook has it (remove the registration in GitHub, install again with a new token); the tab says so.

## ADRs to amend (for the owner)

ADR 0003: new job types `runner_read` and `runner_restart`.
