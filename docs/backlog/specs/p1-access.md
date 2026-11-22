# P1-ACCESS: sign-in with a Google allowlist and TOTP

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.3, FR-S.2).

## Context

[ADR 0006](../../decisions/0006-operator-authentication.md), mirroring fleet-cmdb ADR 0006 and its P1-ACCESS and P3-S09 specs.

## Scope

- OmniAuth Google with CSRF protection; allowlist managed by rake tasks; no passwords.
- TOTP enrolment with recovery codes; a step-up window of 5 minutes; a documented console reset.
- Destructive actions require typing the resource name.

## Acceptance criteria

- [ ] Every route except sign-in, the OAuth callback and `/up` redirects anonymous requests to sign-in (route-enumeration spec).
- [ ] An approval without a valid TOTP code, or with a reused one, is refused (spec).
