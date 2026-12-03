# P1-AUDIT: append-only audit log

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.4).

## Context

Same rule as fleet-cmdb FR-S.3.

## Scope

- `audit_events` table with a trigger that refuses update, delete and truncate.
- A read-only audit view filterable by actor, action and target.
- Record what P1-ACCESS left for this issue, as fleet-cmdb does: sign-ins, allowlist changes (the `operators:*` tasks, with the system as actor), and every second-factor event (set up, moved to a new phone, new recovery codes, each step-up attempt accepted or refused with its purpose, a recovery code used, a lock, the console reset). The hooks are the methods in `app/services/second_factors.rb`, `second_factors/step_up.rb`, `operator_sign_in.rb` and `operator_allowlist_entry.rb`.

## Notes from the build

- Screen: [audit.html](../../mockups/console/audit.html) (#69), a tab on Activity at `/activity/audit`.
- Ported from fleet-cmdb without its partitioning (the console's log is small): `audit_events` has no foreign keys, so an event outlives what it names, and stores `actor_label` and `target_label` (who and what it was at the time) so the log reads the same after a record is gone or an email changes. The time comes from the database clock at the insert (`clock_timestamp()`), not the transaction's start. The request id is always the server's own: a client's `X-Request-Id` is dropped (`lib/server_request_id.rb`).
- The trigger is versioned SQL under `db/functions` and `db/triggers` (the `fx` gem) and is dumped into `db/schema.rb`, so every database built from the schema is guarded.
- Secrets: `Audit.record(..., secrets: ["api_token"])` stores names only, in `secrets_changed`. A changeset key with a word that names a secret (`token`, `key`, `code`, `password`, `seed`, `pin` and others, in any case style; counts such as `codes_issued` excepted) raises outside production and is filtered in production.
- Every hook is proven to commit its event with its change, and neither alone, by specs that run outside the test transaction (`spec/services/audit_transactions_spec.rb`).
- What is recorded today: sign-ins (with name or email changes as before and after values), allowlist changes (the `operators:*` tasks act as the system), and every second-factor event. Approvals, runs, integration and setting changes add their actions to `Audit::Actions` as they arrive.
- Known limit, as in fleet-cmdb before its hardening: the console's database role owns the table, so it could drop the trigger with DDL. The application has no path that does, and a separate owner role is a later hardening step if the threat model calls for it.

## Acceptance criteria

- [ ] The database refuses update and delete on audit rows (spec against the real database).
- [ ] Operator edits record before and after values, with secrets shown as names only.
