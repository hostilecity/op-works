# Homelab Cloud console

The Rails app that manages the homelab's VMs (Terraform), services (Ansible) and hardened images (Packer). Requirements, decisions and the approved mockups are in [`../docs/`](../docs/); how work is run is in [`../AGENTS.md`](../AGENTS.md). Stack: Rails 8.1, PostgreSQL, Solid Queue, Solid Cache and Solid Cable, Hotwire, Tailwind, RSpec ([ADR 0002](../docs/decisions/0002-console-stack.md)).

## Setup

Ruby 3.4.13 (`.ruby-version`) and PostgreSQL. `config/database.yml` sets no host or user, so libpq's environment (`PGHOST`, `PGUSER`, `PGPASSWORD`) or your local socket decides.

```sh
cd console
bin/setup          # gems, databases, then starts bin/dev (web on :3000, Tailwind watcher)
bin/ci             # rubocop, bundler-audit, importmap audit, brakeman, RSpec at 100% line coverage
```

## What is here (Phase 1, P1-APP)

- The console's layout from the approved mockups (FR-S.6): top bar with the project picker (FR-S.7) and search, the left navigation (a scrolling row at phone width), page headers with text actions, and status shown as an icon plus words (`ApplicationHelper#status`).
- The six areas, each with an empty state that names the phase that fills it.
- A strict content security policy: same-origin only, no inline scripts or event handlers, no web fonts (NFR-1).
- Projects are listed in `config/console.yml` and match `tf-config/projects/<name>/`.

## Ready for Kamal (ADR 0011)

- `Dockerfile`: runs as uid 1000 with code and gems owned by root, so the root file system can be read-only; Puma listens on plain HTTP port 3000. The entrypoint runs `db:prepare` for the web role only.
- `config/deploy.yml`: the `web` role (behind kamal-proxy, health check `/up`) and the `worker` role (`bin/jobs`, no proxy, no published port, its own data volume), both with the same hardening flags. Settings come from the environment and secrets from `.kamal/secrets`; nothing in either file is a value.
- In production the app answers only on `APP_HOST` and `ORIGIN_HOST`, except `/up`, which kamal-proxy checks on the container's own address. `TRUSTED_PROXIES` (the kamal network's subnet) is the only source allowed to name the visitor's address.
- The deploy itself, `/health` and the pause around running applies are P1-DEPLOY (#22).

Nothing here signs anyone in yet (P1-ACCESS, #18), so the app must not be published until that lands; P1-DEPLOY (#22) waits for it.

## CI

`.github/workflows/console-ci.yml` runs `bin/ci` against PostgreSQL on GitHub-hosted runners for every PR that touches `console/`, renders `config/deploy.yml` with dummy settings (`kamal config`), builds the image, and runs the web and worker containers with the deployment's flags to check `/up`, host checks and that the worker stays up. Require its "Console CI" job in branch protection: it always reports, and passes when `console/` did not change.
