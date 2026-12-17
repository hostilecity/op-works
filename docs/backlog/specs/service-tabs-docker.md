# SERVICE-TABS-DOCKER: a Docker tab with containers, logs, restarts, DNS checks and disk use

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2, FR-6.7). Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md). Related: [MOVE-RESTARTS-SERVICES](move-restarts-services.md) (#275). Mockups: [`services-v3-docker.html`](../../mockups/console/services-v3-docker.html), [`services-v3-docker-actions.html`](../../mockups/console/services-v3-docker-actions.html).

## What it shows, and where it comes from

One read-only run, `docker_read`, over SSH with Ansible one-shot commands: `docker ps -a --format json`, `docker inspect` (state, health, start time, restart policy, published ports, labels, `ResolvConfPath`), `docker system df -v`, and the engine and compose versions. Stored as one JSON row per instance with its time; shown as "As of <time>", refreshed hourly and by Refresh.

- **Containers:** name and role (postgres service, Kamal app, Kamal proxy, old release kept for rollback, one-off), image and tag, state and health, uptime, restart policy, ports, DNS check and an image hint.
- **DNS check:** #275's check (each container's upstream resolvers from its resolv.conf, read on the host), run with every read. A failing one says "Restart it to fix".
- **Image hints:** the local image's age, and whether the tag's digest in its registry differs (`docker buildx imagetools inspect` from the worker, anonymous, public registries only). Kamal-deployed images say they are updated by the app's own deploy; the console never pulls them.
- **Disk used by Docker:** images, build cache, volumes and containers, with what can be freed.

## Actions

Each action appears once, in the section it acts on (owner, 2026-12-16): Restart all and Check DNS in the Containers header, Restart and Logs on a container's row, Remove unused images under Disk. There is no Actions card and no Run/Confirm tags; confirmation is in each dialog. Each is a worker run, audited with who started it, with typed parameters checked against the last read:

- **Restart all containers** is #275's `services_restart` run (its button moves from the Services tab, MOVE-RESTARTS-SERVICES item 5, to this tab; that spec is amended to say so): long-lived containers only, dependencies first, kamal-proxy last, waiting for a runner job, each container's downtime logged, DNS checked after. Confirm.
- **Restart a container:** the same run limited to one container (and its DNS check). Confirm, saying what drops (kamal-proxy drops every open connection).
- **Logs:** `docker logs --tail N --timestamps` (200 or 1,000 lines). Read-only, no confirmation.
- **Check DNS:** the check alone. Read-only.
- **Remove unused images:** `docker image prune -a` with no filter that would remove an image a container uses; stopped containers (Kamal's rollback) keep theirs. Build cache is left. Confirm, listing the images and the size freed.

## Logs, secrets and personal data (decision for the owner)

Logs can hold secrets and personal data (customers' emails, IP addresses). Proposed: **redact on the worker, show once, never store.**

- **Redaction, best effort:** `RunLog::Masker` with the run's own secret values (those it injected for the VM's services), plus patterns (`password=`, `token`, `secret`, `Authorization:`/`Bearer`, `postgres://user:pass@`, private key blocks, long base64 or hex runs after a key name) replaced with `[redacted]`. Emails and IP addresses are not redacted (the app's own logs need them to be useful); the tab says logs may carry them and that redaction is best effort.
- **Not the run log.** A run's output today goes through `RunLog`, which stores every line as a `RunLogLine` row and broadcasts it. `container_logs` must not: the job writes only its own notes (what it read, how many lines, how it ended) through `RunLog`, and sends the container's lines over a separate Turbo Stream for that one run and user, with no row written and nothing cached. A page opened later shows "Read 200 lines at 14:02; read again to see them".
- **Tests:** a job spec feeds lines holding a known secret and an email and proves `run_log_lines` holds only the job's notes (no container line), the stream carries `[redacted]` for the secret, and Activity has "Read 200 lines of shadetree-web-4f1c2a9" and who.

Alternative: no log viewer, only a copyable `ssh … docker logs` command.

## ADRs to amend (for the owner)

- ADR 0003: new job types `docker_read`, `container_logs` (with its unstored stream), `docker_prune`, and `services_restart` taking one container.
- [MOVE-RESTARTS-SERVICES](move-restarts-services.md) item 5: Restart services is on the Docker tab, not the Services tab.
