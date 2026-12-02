# P1-APP: console Rails app, layout and CI

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.1, FR-S.6, NFR-4).

## Context

[ADR 0002](../../decisions/0002-console-stack.md). Look and feel: [the mockups](../../mockups/console/index.html).

## Scope

- `rails new console` with PostgreSQL, Tailwind, Solid*; RSpec.
- Layout: top bar (project, search, help, account), left navigation, page header with text actions, tables with status icons, per [Main](../../mockups/console/overview.html).
- CI workflow for `console/` and a separate one for `tf-config/`, `ansible/` (ansible-lint) and `images/` (packer validate), both on GitHub-hosted runners only.
- ansible-lint starts at the `min` profile (the existing tasks pass it; the default profile finds 31 style issues that the Phase 4 role rewrite fixes). `ansible/requirements.yml` lists the collections.
- Ready for Kamal ([ADR 0011](../../decisions/0011-console-deploys-with-kamal.md)): a `console/Dockerfile` that runs as a non-root user with a read-only-friendly file system and listens on plain HTTP port 3000; a `/up` route that answers 200 without a host check (the health check kamal-proxy uses; `/health` is the richer one, P1-DEPLOY); a worker command (`bin/jobs`); and `console/config/deploy.yml` with the `web` and `worker` roles, checked in CI with `kamal config` using dummy settings.
- The deploy file is written as in Shadetree (`config/deploy.yml` there): settings from the environment, secrets from `.kamal/secrets`, never values in the file.
- The app is not published before P1-ACCESS: P1-DEPLOY is blocked by it.
- Deferred from this issue: the account element in the top bar (P1-ACCESS adds the account menu), and tables and status icons on real pages (the helpers and styles exist; P1-IMPORT renders the first table).

## Acceptance criteria

- [ ] `console/` boots with PostgreSQL and Solid Queue, and the layout matches the approved mockups at desktop and phone width.
- [ ] CI runs rubocop, brakeman, bundler-audit and RSpec on PRs touching `console/`, and `terraform fmt -check` and `validate` on `tf-config/`.
- [ ] The image builds from `console/Dockerfile`, `/up` answers, and `kamal config` validates `console/config/deploy.yml` in CI.
