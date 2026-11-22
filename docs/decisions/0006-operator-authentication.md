# ADR 0006: Operator authentication

- Status: Proposed
- Decision issue: DEC-06
- Requirements: `FR-S.2`, `FR-S.3`, `AC-1.4`, `AC-2.4`

## Context

A hijacked console session can create and destroy VMs. fleet-cmdb solved the same problem (fleet-cmdb ADR 0006): Google OIDC cannot force a fresh login, so the second factor lives in the app.

## Decision

- Cloudflare Access in front of the console, then Google OAuth against an email allowlist in the app; no passwords and no sign-up. The first operator is added from the command line.
- Every approval (FR-S.2) needs a TOTP code checked on the server, with recovery codes and a documented console reset for a lost authenticator.

Rejected: Access alone (the app would trust a header); passkeys (not built in fleet-cmdb either; revisit together).

## Consequences

- Same sign-in as fleet-cmdb, so one mental model and possibly shared code.
- An approval cannot be scripted from a stolen session cookie without the authenticator.
