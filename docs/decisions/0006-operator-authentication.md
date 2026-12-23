# ADR 0006: Operator authentication

- Status: Proposed
- Decision issue: DEC-06
- Requirements: `FR-S.2`, `FR-S.3`, `AC-1.4`, `AC-2.4`

## Context

A hijacked console session can create and destroy VMs. fleet-cmdb solved the same problem (fleet-cmdb ADR 0006): Google OIDC cannot force a fresh login, so the second factor lives in the app.

## Decision

- Cloudflare Access in front of the console, then Google OAuth against an email allowlist in the app; no passwords and no sign-up. The first operator is added from the command line.
- Every approval (FR-S.2) needs a second factor checked on the server: a TOTP code or a recovery code, with a documented console reset for a lost authenticator. One accepted code lasts for the working session, 8 hours. The actions FR-S.2 lists always need a new code. (Amended by the owner, 2026-12-22; before, every approval needed its own code.)

Rejected: Access alone (the app would trust a header); passkeys (not built in fleet-cmdb either; revisit together).

## Consequences

- Same sign-in as fleet-cmdb, so one mental model and possibly shared code.
- For up to 8 hours after a code, a stolen or unlocked session can approve changes without the authenticator. The owner was told this and accepted it on 2026-12-22. The actions FR-S.2 lists still need a new code, but some have ways round them within the 8 hours ([CODE-DIALOG's spec](../backlog/specs/code-dialog.md), "What gets weaker").
