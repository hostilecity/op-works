# P1-AUDIT: append-only audit log

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.4).

## Context

Same rule as fleet-cmdb FR-S.3.

## Scope

- `audit_events` table with a trigger that refuses update, delete and truncate.
- A read-only audit view filterable by actor, action and target.
- Record what P1-ACCESS left for this issue, as fleet-cmdb does: sign-ins, allowlist changes (the `operators:*` tasks, with the system as actor), and every second-factor event (set up, moved to a new phone, new recovery codes, each step-up attempt accepted or refused with its purpose, a recovery code used, a lock, the console reset). The hooks are the methods in `app/services/second_factors.rb`, `second_factors/step_up.rb`, `operator_sign_in.rb` and `operator_allowlist_entry.rb`.

## Acceptance criteria

- [ ] The database refuses update and delete on audit rows (spec against the real database).
- [ ] Operator edits record before and after values, with secrets shown as names only.
