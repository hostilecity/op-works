# RUNNER-REGISTRATION-SCOPE: a GitHub runner install registers to one organization or one repository, with a runner count

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.2). Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md) (its proposed amendment for this issue), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Mockups: [`integrations-github-app.html`](../../mockups/console/integrations-github-app.html), [`services-v3-runner-install.html`](../../mockups/console/services-v3-runner-install.html), [`services-v3-runner-registered.html`](../../mockups/console/services-v3-runner-registered.html), [`services-v3-runner-change.html`](../../mockups/console/services-v3-runner-change.html), [`services-v3-runner-remove.html`](../../mockups/console/services-v3-runner-remove.html). Builds on [SERVICE-TABS-RUNNER](service-tabs-runner.md) and [RUNNER-DOCKER-OPTIONAL](runner-docker-optional.md).

## The owner's decisions (2026-12-19)

- Install only installs the GitHub runner package; the owner registers many organizations and repositories. What a job deploys is the workflows' business.
- One registration target per install: an organization or one repository, picked from dropdowns, and changeable at any time. An instance never mixes targets; more targets means installs on other instances.
- An install sets how many runners register to its target, so jobs can run in parallel.
- **One GitHub App** is the console's GitHub integration, configured in Settings › Integrations. In this issue it registers runners and fills the account and repository dropdowns. Replacing the fine-grained token for the infrastructure repository's work (clone, push, pull requests, CI reads) is a separate, later step: GITHUB-APP-REPLACES-TOKEN. Only the worker holds the app's private key, and it mints an installation token for each use, narrowed to that use's repositories and permissions.
- **One shared user** for all of an install's runners, created once at install. Each runner gets its own folder and service, all owned by that user. Its name is an optional install input, **User**, `runner` by default (owner, 2026-12-19).
- op-works is a generic platform: "the infrastructure repository" is whichever repository the operator configures, and the examples here (`example-org`, `example-org/web-app`, `jane-doe/side-project`) are made up.

## Install

- **Account:** a dropdown of the organizations and user accounts where the console's GitHub App is installed, each marked Organization or User.
- **Registered to:** "The whole organization" (organizations only) or "One repository", with a dropdown of the repositories the app's installation on that account can see. A user account offers one repository only.
- **Runners:** a number, 1 by default, at most 20 (the catalog entry's `max`). Each is its own registration and its own runner service on the instance, named `<instance>-1`, `<instance>-2` and so on (on `runner`: `runner-1`, `runner-2`).
- **Labels:** besides self-hosted, Linux and X64; every runner of the install has the same labels.
- **User** (optional, `runner` by default): the one system user every runner of the install runs as. Checked on the server: a valid Linux username (`^[a-z_][a-z0-9_-]{0,31}$`), not `root`, not the instances' admin user (the Instance access integration's), not an account that already exists on the instance unless this role created it (a human or system account), and not a name another catalog role or the system uses (such as `cloudflared` or `postgres`), from the list in the catalog entry (the input's `reserved`). The role checks the same again on the instance before creating it. **Fixed after install** (chosen as the simplest safe reading): Change registration doesn't offer it, and changing it means Remove and install again, since a running job and every runner's files belong to the old user.
- No registration token is asked: the worker gets one per runner at apply (below).
- The services file holds the non-secret inputs only: `target` (`org:<login>` or `repo:<owner>/<name>`), `runners`, `labels` and `user`. The pull request shows them.
- As built: the runner is installed from an instance's Services tab only. A request's Services step doesn't offer it, as it doesn't Cloudflare Tunnel, since its target is chosen from the GitHub App's installations.

### The GitHub App integration

A new provider in `Integrations::Catalog`, `github_app`, shown as the GitHub integration; the existing `github` token stays, shown as "GitHub token", until GITHUB-APP-REPLACES-TOKEN. While it passes and the app is set up, its row's status reads "Replaced by GitHub App"; a failing token still shows its failure, since it still does the infrastructure repository's work. Fields: App ID (plain), the infrastructure repository (plain, `owner/name`; used by that later step) and Private key (secret, write-only, sealed to the worker's key like every credential). Saving needs a fresh second factor (a code typed for that save, even inside the window an earlier code opened) and is audited with the secret by name only. Its check signs in as the app (a JWT from the key), lists the installations and their repositories, and checks each installation's permissions against those below, failing with the missing one named. Mockup: [`integrations-github-app.html`](../../mockups/console/integrations-github-app.html).

### Where the dropdowns come from

The web app holds no credential (ADR 0003), so it never calls GitHub. The GitHub App integration's check (`integration_check`, run by the worker) lists the app's installations (`GET /app/installations`) and each installation's repositories (`GET /installation/repositories` with that installation's token), and stores the logins, account types and repository full names, nothing secret. The dropdowns list only the accounts and repositories that the integration's last passing test, or a read since, found, with the time; anything else doesn't appear. **Refresh** in the dialog starts that read (`repository_read`): the two listings alone, kept in place of the test's, while the test goes on saying whether the app works. An account where the app lacks a permission is left out. What was typed and chosen in the dialog stays. An account that is gone from the new list stays chosen, marked "not found", and the server refuses it: another in its place would be another target. The dialog shows no permission check: the test reads each installation's granted permissions and fails naming a missing one (owner, 2026-12-19).

No repository is chosen for the person: the list starts with "Choose a repository", or says "No repositories". The server refuses a repository of another account than the one chosen. "Give the app access" opens the installation's page on GitHub, made from the stored account and installation id. On Change registration, a repository that isn't in the list any more, such as one renamed since, stays chosen and is marked "not found"; the new name is beside it.

## GitHub App permissions

The app's whole permission set, in one place:

| For | Permissions |
| --- | --- |
| The infrastructure repository (used from GITHUB-APP-REPLACES-TOKEN) | Repository › Contents, Read and write; Pull requests, Read and write; Actions, Read; Metadata, Read |
| Organization runners | Organization › Self-hosted runners, Read and write |
| Repository runners | Repository › Administration, Read and write (GitHub requires it to register a repository's runner); Actions, Read (the jobs read); Metadata, Read |

Administration also allows much more on a repository (settings, collaborators, deletion), so install the app only on the repositories that will be registered.

Each installation token the worker mints carries only what its use needs: a runner registration gets Self-hosted runners for that one organization, or Administration for that one repository; the jobs read gets Actions and Metadata, read only, for the target's repositories.

The install dialog assumes the integration has passed and shows no permission check (owner, 2026-12-19). Without a GitHub integration that has passed, the runner's card isn't installable: it shows Not offered, with one line linking to the integration. If registration still fails at apply (a permission removed since the test, say), the services apply fails and its run says why, as any apply failure does; there is no separate screen for it.

## The registration token

- Short-lived (an hour), minted by the worker at apply with the installation's token: `POST /orgs/{org}/actions/runners/registration-token` or `POST /repos/{owner}/{repo}/actions/runners/registration-token`, one per runner being registered; removal tokens the same way (`.../remove-token`).
- Passed to the play through the environment, read by a `no_log: true` task, and given to `config.sh` through its environment (`ACTIONS_RUNNER_INPUT_TOKEN`, as today) or a root-only file removed after use. Never on a command line, and never in git, a services file, a run log, Activity or the database. The `registration_token` secret input of today's catalog entry goes.
- As built: the task hands the token to a small shell on stdin (the command module's `stdin`), which reads it into `ACTIONS_RUNNER_INPUT_TOKEN` and execs `config.sh`; a task's `environment:` isn't used, since Ansible puts it in the remote command line `ps` shows. A Python test checks no task passes a token in its environment or command line.
- As built, minting: every services apply whose main file lists the runner mints a registration token for each runner, so a runner deregistered since is registered again; it is required for a change of the runner (the change records `runner_change`) and best effort otherwise. Removal tokens are minted only for a change that installs, changes or removes the runner, or Check and approve's apply of main as it is, best effort, for the target being replaced. Before anything changes on the instance, the role checks every runner it would register (again) has its token; one that would be re-registered without one fails the run with "Check and approve to finish the runner's change". `config.sh remove` runs `--unattended`, with a two-minute timeout, and only with a removal token. If GitHub won't mint them (the app no longer installed there, say), or the GitHub integration is gone, the apply goes on and says so: Remove is always possible, and the sweep, or the owner, deletes what GitHub still lists. All of it happens before any play runs.
- As built, orphans: the sweep runs once the role has run, whether the play finished or not (chosen over recording each runner's target on the instance). GitHub won't delete a runner running a job, which is left as it is. It also deregisters, on the old target, an idle runner the play didn't reach because it failed earlier: until an apply registers it again (Check and approve finishes the change), that runner's service keeps restarting, unable to sign in.

## The role: the count's runners, all for one target

- Today's rule, exactly one `actions.runner.*` service (in `runner_read.yml` and `runner_restart.yml`), becomes: the count's runner services, all registered to the install's one target. Each runner has its own folder, `/opt/actions-runner/<name>`, and its own unit. Any other `actions.runner.*` unit makes the read report it and the apply fail, as two units do now.
- The #312 protections hold for each runner: root runs nothing from a job-writable folder, never follows a link a job left, and reads no file's content from a runner's folder. As built, root also never writes inside a runner's folder: the release is unpacked into it, an old registration cleared and Remove's contents deleted as the runners' user. Everything the role refuses (another runner service, a user it didn't create, a changed user) it refuses before it changes anything on the instance. As built, that is stronger than one runner had it, since a shared user means a job on one runner can write every runner's folder: `installdependencies.sh` runs from root's own copy of the checked release (`/usr/local/lib/op-works/github-runner/release`), unpacked in the same run and removed after; and each runner's unit is one root writes (`/etc/systemd/system/actions.runner.<name>.service`, as `svc.sh` would write it), whose program runs as the runners' user, so `svc.sh` is never run. The install's shared user (`github_runner_user`, from the User input) is created once at install and owns every runner's folder (`/opt/actions-runner/<name>`) and is the user each runner's service runs as; root records that it created it in its own folder, which is how the role tells its user from an account it didn't create. What each runner was registered with is recorded in root's own folder too (`/usr/local/lib/op-works/github-runner/<name>.registered`, no longer `.op-works-runner` in the runner's folder) and compared on every run; the removal tokens are for the target in the last applied services file, never one read from the instance. The multi-runner logic (names, the strict unit pattern, what each runner needs) is a filter plugin, `ansible/filter_plugins/github_runner.py`, tested in `ansible/tests/test_github_runner.py`.
- The Docker clean-up's "never while a job runs" covers every runner of the instance: it runs only when none has a `Runner.Worker`.

## Change registration

- From the tab's Registration card. The same dropdowns, count and labels, but not User, which is fixed after install; it opens a services change like install.
- **Target changed:** every runner re-registers. For each one, after its running job ends (up to 30 minutes, as Restart; a job still running fails the run with that runner unchanged), the role stops its service, runs `config.sh remove` with a removal token for the old target, then registers it to the new target and starts it. After the run, the worker lists the old target's runners and deletes any still there by the install's names, so a failed `remove` doesn't leave one behind.
- **Count only:** more adds `<instance>-<n+1>` and on; fewer removes the highest-numbered ones, each after its running job, deregistered from GitHub first. The others are untouched.
- **Labels only:** each runner re-registers to the same target with the new labels, after its running job.

## Remove

Remove deregisters every runner from GitHub (after its running job, with a removal token, then the worker's check that none is left), then stops and removes each runner's service and folder, and, as built, the Docker clean-up and the user the role created (after checking the name root recorded is a user name the role would have made, and killing any process a job left under it), with root's records. The instance stays. It asks for no typed name (the mockup has none): it removes the runners, not the instance. It opens a change like any remove; the tab goes once it is applied.

## The tab

- **Registered to** once, on the Registration card: the organization or the repository, linked to GitHub; with the count and the shared labels. Change registration and Restart runners sit there; Remove stays on About.
- **Runners:** each with its own status (Online, Busy, Offline) and current job, from the instance (`runner_read`, per unit).
- **Last jobs:** every runner's, from GitHub, kept where `runner_name` is one of the install's names. For a repository target, that repository's recent workflow runs as today. For an organization target, the recent workflow runs of the repositories the installation sees in it (`GET /installation/repositories`, then each one's runs since the last read), each job showing its repository. The note today's tab shows for a runner outside the integration's repository goes.
- **Restart runners** is one action for all of the install's runners (the simplest): each restarts when its own job ends; one still busy after 30 minutes fails the run and is left running, the others are restarted.

## Trust

Jobs share the machine: parallel jobs run side by side on one instance, and with Docker on it any job is as good as root there. Under the one shared user, a job running on a sibling runner can read a registering runner's token from config.sh's environment while it registers. An organization target means any repository in the organization can send jobs to it. Keep the infrastructure repository's runner on its own instance, registered to that repository alone.

## Out of scope

- More than one target per install.
- Runner groups (an organization's runners go to its default group, as GitHub has it).
- Ephemeral runners.

## ADRs to amend (for the owner)

ADR 0003: the GitHub App credential (the owner's decision), opened only by the worker, minting narrowed installation tokens per use, with the permissions above; registration and removal tokens minted at apply; `runner_read` reading every runner of an install and jobs across an organization's repositories; `runner_restart` restarting all of them.
