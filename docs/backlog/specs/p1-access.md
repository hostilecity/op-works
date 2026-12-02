# P1-ACCESS: sign-in with a Google allowlist and TOTP

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.3, FR-S.2).

## Context

[ADR 0006](../../decisions/0006-operator-authentication.md), mirroring fleet-cmdb ADR 0006 and its P1-ACCESS and P3-S09 specs.

## Scope

- OmniAuth Google with CSRF protection; allowlist managed by rake tasks; no passwords.
- TOTP enrolment with recovery codes; a step-up window of 5 minutes; a documented console reset.
- Destructive actions require typing the resource name.
- Screens: [signin.html](../../mockups/console/signin.html) and [account.html](../../mockups/console/account.html) (#66).

## Notes from the build

- Ported from fleet-cmdb (its P1-S01 and P3-S09), with its numbers (mockup Q6): sessions end after 2 hours idle or 12 hours (`SESSION_IDLE_MINUTES`, `SESSION_ABSOLUTE_HOURS`); a code opens a 5-minute window per session; 5 wrong codes in 15 minutes lock for 15 minutes, per operator; 10 recovery codes; a fresh Google sign-in within 10 minutes before a key is shown. Sessions are server-side and revocable; the cookie holds a random token.
- The TOTP keys are encrypted with Active Record encryption from `SECOND_FACTOR_KEY` through their own key provider (`SecondFactorKeyProvider`), and recovery codes are HMACs keyed from it. The app sets no global encryption key, so P1-INTEGRATIONS must give its credentials their own worker-only key; a plain `encrypts` fails rather than using this one (review R67-1). It is its own key: not `SECRET_KEY_BASE` (rotating that signs everyone out but must not destroy every factor) and not the integrations' decryption key, which only the worker holds (ADR 0003). It and the Google client are `web` secrets in `config/deploy.yml`; the worker gets `CONSOLE_ROLE=worker` and boots without them.
- Approvals arrive with P1-RUNS: each declares `require_second_factor "approve"` (`SecondFactorRequired`) and renders `second_factors/prompt` in its form. The acceptance spec uses a controller that exists only in the spec. Typing a name is `ConfirmsName` with `shared/confirm_name`, used first by retiring an instance.
- Audit records for sign-in and second-factor events are P1-AUDIT's (listed in its spec).
- Turbo Native's navigation routes and the Action Cable mount are turned off, and the route-enumeration spec fails on any mounted app it can't check (review R67-2). P1-RUNS mounts Action Cable with a connection that authenticates the operator session.
- In development without `GOOGLE_CLIENT_ID`, sign-in is local as `DEV_OPERATOR_EMAIL` (review R67-8). Never outside development.

## Acceptance criteria

- [ ] Every route except sign-in, the OAuth callback and `/up` redirects anonymous requests to sign-in (route-enumeration spec).
- [ ] An approval without a valid TOTP code, or with a reused one, is refused (spec).
