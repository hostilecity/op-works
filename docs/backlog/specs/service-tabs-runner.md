# SERVICE-TABS-RUNNER: a GitHub runner tab with status, current job and last jobs

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2). Runbook: [`runner-vms.md`](../../runbooks/runner-vms.md). Mockup: [`services-v3-runner.html`](../../mockups/console/services-v3-runner.html), drawn for the runner VM in its own public tenant `runner` (owner's decision).

## What it shows, and where it comes from

- **From the VM** (`runner_read`, over SSH, every 5 minutes and by Refresh): the service's state (`systemctl is-active`), whether a `Runner.Worker` process runs (busy), the current job's workflow and job name from the newest `_diag/Worker_*.log` header (no step output), the runner's version and labels from `.runner`, and the work folder's size against the role's disk limit.
- **From GitHub** (the GitHub integration's existing Actions read; no Administration permission): the repository's recent workflow runs and their jobs, kept where `runner_name` matches. Each links to GitHub.
- Status: Online (service active, idle), Busy (a job runs), Offline (service not active, or the VM unreachable, saying which).

## Actions

- **Restart runner** (on the Runner card; no Actions card, and Refresh is the tab's own): a worker run, confirmed and audited, that waits for the current job to end (up to a timeout, then fails with Retry) and restarts the service. It never cuts a running job.
- **Refresh:** read-only.
- Changing labels or the repository stays as the runbook has it (remove the registration in GitHub, install again with a new token); the tab says so.

## ADRs to amend (for the owner)

ADR 0003: new job types `runner_read` and `runner_restart`.
