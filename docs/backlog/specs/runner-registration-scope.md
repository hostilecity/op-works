# RUNNER-REGISTRATION-SCOPE: a GitHub runner install registers to one organization or one repository, with a runner count

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.2). Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md) (its proposed amendment for this issue), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Mockups: [`integrations-github-app.html`](../../mockups/console/integrations-github-app.html), [`services-v3-runner-install.html`](../../mockups/console/services-v3-runner-install.html), [`services-v3-runner-registered.html`](../../mockups/console/services-v3-runner-registered.html), [`services-v3-runner-change.html`](../../mockups/console/services-v3-runner-change.html), [`services-v3-runner-remove.html`](../../mockups/console/services-v3-runner-remove.html). Builds on [SERVICE-TABS-RUNNER](service-tabs-runner.md) and [RUNNER-DOCKER-OPTIONAL](runner-docker-optional.md).

## The owner's decisions (2026-12-19)

- Install only installs the GitHub runner package; the owner registers many organizations and repositories. What a job deploys is the workflows' business.
- One registration target per install: an organization or one repository, picked from dropdowns, and changeable at any time. An instance never mixes targets; more targets means installs on other instances.
- An install sets how many runners register to its target, so jobs can run in parallel.
- A **GitHub App**, configured in Settings › Integrations as a new integration beside the existing GitHub token (which keeps op-works' changes and clones), registers the runners and fills the account and repository dropdowns. Only the worker holds its private key.

## Install

- **Account:** a dropdown of the organizations and user accounts where the console's GitHub App is installed, each marked Organization or User.
- **Registered to:** "The whole organization" (organizations only) or "One repository", with a dropdown of the repositories the app's installation on that account can see. A user account offers one repository only.
- **Runners:** a number, 1 by default. Each is its own registration and its own runner service on the instance, named `<instance>-1`, `<instance>-2` and so on (on `runner`: `runner-1`, `runner-2`).
- **Labels:** besides self-hosted, Linux and X64; every runner of the install has the same labels.
- No registration token is asked: the worker gets one per runner at apply (below).
- The services file holds the non-secret inputs only: `target` (`org:<login>` or `repo:<owner>/<name>`), `runners` and `labels`. The pull request shows them.

### The GitHub App integration

A new provider in `Integrations::Catalog`, `github_app` ("GitHub App"), beside `github`: fields App ID (plain) and Private key (secret, write-only, sealed to the worker's key like every credential). Saving needs a fresh second factor and is audited with the secret by name only. Its check signs in as the app (a JWT from the key), lists the installations and their repositories, and checks each installation's permissions against those below, failing with the missing one named. Mockup: [`integrations-github-app.html`](../../mockups/console/integrations-github-app.html).

### Where the dropdowns come from

The web app holds no credential (ADR 0003), so it never calls GitHub. The GitHub App integration's check (`integration_check`, run by the worker) lists the app's installations (`GET /app/installations`) and each installation's repositories (`GET /installation/repositories` with that installation's token), and stores the logins, account types and repository full names, nothing secret. The dialog shows that list with its time and a Read again link, which starts the check. The same check reads each installation's granted permissions, which is what the dialog's permission line shows.

## GitHub App permissions

- **Organization › Self-hosted runners: Read and write**, for an organization target: registration and removal tokens, and listing and deleting the organization's runners.
- **Repository › Administration: Read and write**, for a repository target: GitHub requires it to register a repository's runner. It also allows much more on that repository (settings, collaborators, deletion), so install the app only on the repositories that will be registered.
- **Repository › Actions: Read**, for the jobs read (below).
- **Repository › Metadata: Read** (GitHub's default).

Install is refused while the chosen account's installation lacks the permission the target needs; the dialog names it, and Check again re-runs the check. Nothing else is asked until it has it.

## The registration token

- Short-lived (an hour), minted by the worker at apply with the installation's token: `POST /orgs/{org}/actions/runners/registration-token` or `POST /repos/{owner}/{repo}/actions/runners/registration-token`, one per runner being registered; removal tokens the same way (`.../remove-token`).
- Passed to the play through the environment, read by a `no_log: true` task, and given to `config.sh` through its environment (`ACTIONS_RUNNER_INPUT_TOKEN`, as today) or a root-only file removed after use. Never on a command line, and never in git, a services file, a run log, Activity or the database. The `registration_token` secret input of today's catalog entry goes.

## The role: the count's runners, all for one target

- Today's rule, exactly one `actions.runner.*` service (in `runner_read.yml` and `runner_restart.yml`), becomes: the count's runner services, all registered to the install's one target. Each runner has its own folder, `/opt/actions-runner/<name>`, and its own unit. Any other `actions.runner.*` unit makes the read report it and the apply fail, as two units do now.
- The #312 protections hold for each runner: root runs nothing from a job-writable folder (`installdependencies.sh` only in the run that unpacked a checked release, `svc.sh` only before the first start), never follows a link a job left, and reads no file's content from a runner's folder. The root-owned record of what each runner was registered with (today `.op-works-runner`) is compared as now, but the target being replaced is taken from the last applied services file, never from the instance.
- The Docker clean-up's "never while a job runs" covers every runner of the instance: it runs only when none has a `Runner.Worker`.

## Change registration

- From the tab's Registration card. The same dropdowns, count and labels; it opens a services change like install.
- **Target changed:** every runner re-registers. For each one, after its running job ends (up to 30 minutes, as Restart; a job still running fails the run with that runner unchanged), the role stops its service, runs `config.sh remove` with a removal token for the old target, then registers it to the new target and starts it. After the run, the worker lists the old target's runners and deletes any still there by the install's names, so a failed `remove` doesn't leave one behind.
- **Count only:** more adds `<instance>-<n+1>` and on; fewer removes the highest-numbered ones, each after its running job, deregistered from GitHub first. The others are untouched.
- **Labels only:** each runner re-registers to the same target with the new labels, after its running job.

## Remove

Remove deregisters every runner from GitHub (after its running job, with a removal token, then the worker's check that none is left), then stops and removes each runner's service and folder. The instance stays. It opens a change like any remove; the tab goes once it is applied.

## The tab

- **Registered to** once, on the Registration card: the organization or the repository, linked to GitHub; with the count and the shared labels. Change registration and Restart runners sit there; Remove stays on About.
- **Runners:** each with its own status (Online, Busy, Offline) and current job, from the instance (`runner_read`, per unit).
- **Last jobs:** every runner's, from GitHub, kept where `runner_name` is one of the install's names. For a repository target, that repository's recent workflow runs as today. For an organization target, the recent workflow runs of the repositories the installation sees in it (`GET /installation/repositories`, then each one's runs since the last read), each job showing its repository. The note today's tab shows for a runner outside the integration's repository goes.
- **Restart runners** is one action for all of the install's runners (the simplest): each restarts when its own job ends; one still busy after 30 minutes fails the run and is left running, the others are restarted.

## Trust

Jobs share the machine: parallel jobs run side by side on one instance, and with Docker on it any job is as good as root there. An organization target means any repository in the organization can send jobs to it. Keep op-works' infrastructure runner on its own instance, registered to op-works alone.

## Build question (for the owner)

- **The runners' user.** Recommended: one `runner` user for all of an install's runners, since their jobs share the machine anyway; one user per runner would keep their work folders apart.

## Out of scope

- More than one target per install.
- Runner groups (an organization's runners go to its default group, as GitHub has it).
- Ephemeral runners.

## ADRs to amend (for the owner)

ADR 0003: the GitHub App credential, opened only by the worker, with the permissions above; registration and removal tokens minted at apply; `runner_read` reading every runner of an install and jobs across an organization's repositories; `runner_restart` restarting all of them.
