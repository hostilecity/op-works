# Backlog

Source for the GitHub issues that track the Homelab Cloud console build, laid out like fleet-cmdb's backlog: **issues are short stubs, and the files in this repository are the source of truth for implementation details.**

| Path | Purpose |
|---|---|
| `issues.yml` | The 38 issues: key, title, milestone, labels, covered requirement IDs, one-sentence goal, 2 or 3 acceptance criteria, blockers |
| `specs/<key>.md` | One file per issue with the implementation details (context, scope, acceptance criteria). This is what agents read |
| `config.yml` | Labels, milestones, and phase gates |
| `import.rb` | Validates the sources and creates the GitHub issues (copied from fleet-cmdb) |

Decisions are not issues: they are ADRs in [`../decisions/`](../decisions/README.md), all proposed until the owner accepts them.

## What a GitHub issue looks like

```
**Goal:** One sentence.

**Covers:** FR-2.2, AC-2.1

**Done when**
- [ ] Acceptance criterion
- [ ] Acceptance criterion

**Details:** docs/backlog/specs/p2-request.md (link)
**Blocked by:** #12, #7
```

If an issue and its spec ever disagree, the spec wins.

## Issues by milestone

| Milestone | Issues |
|---|---|
| Console Phase 0 — Spike | 8: vm module, Packer layout, cloud-init, enrollment spike, state split per project, Shadetree app config out, FLEET-API (fleet-cmdb), acceptance |
| Console Phase 1 — Foundation | 11: app, access, audit, runs, integrations, deploy, import, drift, agents, overview, acceptance |
| Console Phase 2 — Requests | 6: sizes, generated files, approve and apply, request, resize and retire, acceptance |
| Console Phase 3 — Images | 5: build, harden, gates, promote, acceptance |
| Console Phase 4 — Services | 3: roles, install and drift, acceptance |
| Console Phase 5 — Backups | 4: agent and keys, policies, runs and restore tests, acceptance |
| Platform operations | 1: move the runner off `lb` (#50), deferred until the platform works |

`FLEET-API` tracks work done in the fleet-cmdb repository under its own rules; it can start at once and blocks `P1-AGENTS` and `P2-REQUEST`.

## Commands

```sh
ruby docs/backlog/import.rb check   # validate (no network)
ruby docs/backlog/import.rb plan    # print what would be created (no network)
ruby docs/backlog/import.rb apply   # create labels, milestones and issues (needs gh)
```

**Phase gates.** Every issue in a phase with no blocker inside that phase is blocked by the previous phase's acceptance issue. **Traceability.** `check` fails if any `FR-*`, `NFR-*` or `AC-*` ID in `docs/requirements.md` is not covered by an issue, or any `DEC-*` lacks an ADR.

The issues are not created yet: run `apply` once the owner accepts the requirements.
