# SERVICE-TABS-DOCKER: a Docker tab with containers, logs, restarts and disk use

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2, FR-6.7, FR-S.1, FR-S.4, FR-S.6). Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0010](../../decisions/0010-one-terraform-root-per-project.md) (an app's secrets are its own repository's). Related: [MOVE-RESTARTS-SERVICES](move-restarts-services.md) (#275, built).

**Approved by the owner, 2026-12-23:** the redrawn mockups. **Waiting for him:** the question [below](#question-for-the-owner), a setting until he answers.

## What the owner said

- **2026-12-16:** the first mockups were merged (#285). Each action appears once, in the section it acts on.
- **2026-12-23:** asked "Let the planned Docker tab show container logs? Secrets would be hidden as well as we can, and nothing would be stored.", he answered yes.

## Mockups

In `docs/mockups/console/`: `services-v3-docker.html` (the tab), `services-v3-docker-logs.html` (Logs, open), `services-v3-docker-actions.html` (every dialog), `services-v3-docker-states.html` (every state).

**Redrawn on 2026-12-23,** since the first drawings came before the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21):

| Before | Now | Why |
|---|---|---|
| A table of eight columns | A line per container: name, state, Logs, Restart. The rest is in its details, from its name | On a phone the state, Logs and Restart were out of sight |
| Four tiles above it | None | Each said again what a section says |
| Check DNS, and a DNS column | A line on a container that can't look up names. Refresh checks it | Mechanics |
| Logs in a panel on the page | A dialog. Lines wrap | Nothing is read until someone asks |
| "The VM's secret values … become [redacted]" | "Passwords and keys the console recognises are hidden. Others can still show, and so can personal details." | The first wasn't true: the console doesn't know an app's own secrets |
| A result dialog with a table | One status line. The table is in the run | One line of progress |
| "6.4 GB can be freed" | 4.1 GB, what the button frees | The build cache stays |
| Unused images' "Last used" | Not shown | Docker doesn't record it |
| "v0.9.2 is out" | "Newer build: yes", in the details | Only a changed digest can be seen, not a version |
| Recent runs, data root, service version | Gone | They are in Activity, or nobody needs them |
| Order of restart, downtime in seconds | What is down meanwhile | As Reboot, no duration is promised |

## What it reads

`docker_read`: one read-only run, hourly for each instance with docker, and from Refresh. A row per instance with the last read (as `RunnerRead`).

- **A script on the instance picks the fields.** `docker inspect` also has each container's environment, command and labels, which can hold secrets, so its output never leaves the instance.
- **Per container:** name, kind (PostgreSQL, app, proxy, kept for rollback, other), state, health, since when, restarts, image and tag, published ports, whether it starts by itself, and whether it can look up names (`services_restart.py`'s check of its resolvers).
- **Of Docker:** its version, disk use by kind, and the unused images with their sizes.
- **Newer build:** the tag's digest in its registry isn't the one here. Asked by the worker, without signing in, so only for public images, and only of Docker Hub and ghcr.io: an image's name never chooses which host the worker talks to. A `HEAD`, which Docker Hub doesn't count as a pull, once a day for each image and the build an instance has of it. Not known shows nothing. The console never pulls an app's image.

## Restarts

The `services_restart` run, with an optional container. Its button moves here from the Services tab.

- **Restart all** is today's run: Docker itself, then the long-lived containers in order. Restarting Docker also stops any container that doesn't start by itself, so the dialog names those.
- **Restart one** restarts that container alone, then checks it. It doesn't restart Docker. Only one that is running or restarting: Docker's restart would start any other, such as an old release's beside the new one. Retry alone may start one: the one that the last restart to touch it may have left down, by that run's own words, or because how it ended isn't known. Never once a deploy has put a newer one in its place (Kamal's app, role and destination, or Compose's service): the instance's script looks for one again.
- **The container** is checked against the last read and `[a-zA-Z0-9][a-zA-Z0-9_.-]*`, and looked up again on the instance.
- **Confirmed and audited, with no code,** as the runner's restart is.
- **It takes turns** on the instance's Ansible key, with services runs, maintenance switches, reboots and reads. A rename, move, resize, rebuild or retire of the instance has no such key: whichever took its turn first goes first, and the other waits, parked (`DockerRequest`, `Runs::ApplyJob#take_turn!`). A press stands for 15 minutes, as Reboot's.
- **Never on the console's own instance.**
- **A run that stopped midway** isn't known until the next read, which follows every restart.

## Remove unused images

`docker_prune`: `docker image prune --all --force`. Images that a container uses stay, stopped ones too. The build cache stays. Confirmed and audited.

**Risk:** an image that a deploy has just pulled, and no container uses yet, is unused too. That deploy fails and must be run again. It is refused while a GitHub job runs on the instance; a deploy from elsewhere can't be seen. Never on the console's own instance, whose deploys pull an image first.

## Logs

**On demand only.** Logs opens the dialog and starts one `container_logs` run. Nothing reads logs on a schedule or follows them.

**Who sees them:** the operator who pressed, in that one page. Every operator on the allowlist may press; the console has no roles. Another page, tab or operator gets nothing, and neither does the run's own page.

**How much:** the last 200 or 1,000 lines, each cut at 4,000 characters (a line that the instance had to cut loses its last stretch too, which may be part of a secret), at most 512 KB in all. The newest are kept, and the dialog says when older ones are missing.

### Hidden, as well as we can

1. **On the instance,** before anything leaves it: the values in that container's own environment, of 8 characters or more, whose name looks like a secret (`PASSWORD`, `SECRET`, `TOKEN`, `KEY`, `DSN`, `CREDENTIAL`, `_URL` with a password in it). These are the app's own secrets, which the console doesn't know and must not learn.
2. **On the worker:** every service secret the console has (`RunLog::Masker`, with its encoded forms).
3. **On the worker, by shape:** `Authorization` and `Bearer`, cookies, `password=` and the like, a URL's user and password, JSON web tokens, private keys, and long random strings, as `TunnelReadJob.redact` does.

**What is true to say:** those are hidden. A secret in any other form isn't: split over lines, shorter than 8 characters, or encoded in a way we don't know. Emails, addresses and names aren't hidden at all. The dialog says so in two sentences. No text may say that logs are safe to share.

### Never stored in a readable form

**The first spec was wrong here.** It sent the lines as a Turbo Stream "with no row written". In production Action Cable is `solid_cable`: every message is a row in the cable database, kept for a day.

So the lines don't use Action Cable. The request that opened the dialog stays open and waits for them:

1. It makes a key pair in memory and starts the run with the public key.
2. The worker reads the lines over SSH into memory, hides what it can, and seals them to that key, as `CredentialBox` seals a credential.
3. It hands them over with PostgreSQL's `NOTIFY`, in pieces. `NOTIFY` writes no table row, no WAL and no backup. Its queue is files on the server's disk (`pg_notify`), which hold the sealed pieces until PostgreSQL reuses them. The key they need was never written, so nobody can read them.
4. The request opens them and answers with `Cache-Control: no-store`. The key is gone with it. If nobody is listening any more, the lines are lost.

**A request that died can't fill the queue.** The request holds a lock that PostgreSQL frees with its connection. The worker reads and sends only while it is held, and sends nothing once the queue is over 1% full.

**Tried in the build (2026-12-23),** with the two sides as separate processes (`spec/services/sealed_handover_spec.rb`): the words are in no table, dump, log or file of PostgreSQL's. Not tried with two containers.

**Limits:** the request waits 25 seconds, below kamal-proxy's 30, so the worker uses one fixed SSH command, with no clone and no play. The command follows the same host key rule as every sign-in (`Runs::HostKeyRule`): nothing connects while a change of the instance's DNS name is unfinished. One request waits at a time, since a web process has three threads.

They must not reach, each with a spec that puts a known marker in a container's log and looks for it:

| Where | How |
|---|---|
| `run_log_lines` and the run's page | The command's output isn't given to `RunLog`. The log says "Read 200 lines" |
| The database: runs, audit, cable, cache and queue tables | Every table of every database is searched for the marker |
| A file on the worker or the instance | Output is read from a pipe. `Runs::Command#run` writes to a file with `stdout_to`, so it gains a way to keep it in memory |
| Rails' log and PostgreSQL's | Not in a parameter or an error's text. A failed `NOTIFY` can log its text, which is sealed |
| Sentry | Messages are withheld already. No error carries the lines |
| The browser's caches | `no-store`, and left out of Turbo's page snapshot. Closing the dialog removes them |

**Audited:** who, which container and instance, when, and how many lines. Never a line.

## Question for the owner

**Ask for a code before showing logs?** `container_logs_code` in `config/console.yml` decides, and is on until he answers. They can hold secrets and customers' details. Suggested: yes, under the 8-hour rule, as Reboot. Restarts and removing images ask for none, as the runner's restart.

## Docs the build changes

Changed with the build, for the owner's approval with it:

- **ADR 0003:** the job types `docker_read`, `docker_prune` and `container_logs`, and `services_restart`'s container. `container_logs` is the first whose result is in no log: "What it reads goes, sealed, to the one request that asked, and is kept nowhere."
- **FR-S.1** says a run records its full log. It gains: "but for a container's logs, which the run never records."
- **FR-4.2:** what the Docker tab shows and does.
- **[MOVE-RESTARTS-SERVICES](move-restarts-services.md) item 6:** Restart services is on the Docker tab.

## Acceptance criteria

- [ ] The owner has approved the mockups and answered the question.
- [ ] The built screens match at 1400 and 390 px.
- [ ] A read stores no environment, command or label of a container.
- [ ] Restarting one container leaves Docker and the others running. Restart all says what is down and what doesn't come back.
- [ ] Restarts wait their turn with reboots, services runs, renames and maintenance switches, in both orders, and never run on the console's own instance.
- [ ] A marker in a container's log is found in the asking page and nowhere else above, also when the worker is killed, the page is closed, or the run fails midway.
- [ ] Each kind of secret in the three lists is hidden, on one line and at a cut line's edge.
- [ ] Remove unused images keeps every image that a container uses, stopped ones too.
- [ ] Every action is in Activity with who started it.

## Out of scope

Following logs live, searching or downloading them, starting or stopping a container, a shell in one, removing volumes, containers or the build cache, and updating an app's image.
