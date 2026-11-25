# P1-APP: console Rails app, layout and CI

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.1, FR-S.6, NFR-4).

## Context

[ADR 0002](../../decisions/0002-console-stack.md). Look and feel: [the mockups](../../mockups/console/index.html).

## Scope

- `rails new console` with PostgreSQL, Tailwind, Solid*; RSpec.
- Layout: top bar (project, search, help, account), left navigation, page header with text actions, tables with status icons, per [Main](../../mockups/console/overview.html).
- CI workflow for `console/` and a separate one for `tf-config/`, `ansible/` (ansible-lint) and `images/` (packer validate), both on GitHub-hosted runners only.
- ansible-lint starts at the `min` profile (the existing tasks pass it; the default profile finds 31 style issues that the Phase 4 role rewrite fixes). `ansible/requirements.yml` lists the collections.
- The app is not published before P1-ACCESS: P1-DEPLOY is blocked by it.

## Acceptance criteria

- [ ] `console/` boots with PostgreSQL and Solid Queue, and the layout matches the approved mockups at desktop and phone width.
- [ ] CI runs rubocop, brakeman, bundler-audit and RSpec on PRs touching `console/`, and `terraform fmt -check` and `validate` on `tf-config/`.
