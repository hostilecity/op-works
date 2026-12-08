# ADR 0019: The console's errors go to Sentry, messages withheld, capped per kind

- Status: Accepted (decided by the owner, 2026-12-06)
- Decision issue: DEC-19 (#112)
- Requirements: `NFR-3`, `NFR-1`
- Keeps: [ADR 0003](0003-web-and-worker-split.md) (provider credentials stay in the worker; nothing secret leaves it)

## Context

The console's errors reach only its log. The owner decided (2026-12-06) that every app of theirs reports errors to Sentry, all to the one hosted account Shadetree already uses, as a project per app, with Sentry's standard scrubbing. That account's free plan has one quota of 5,000 errors a month for every app together.

The worker talks to providers with their credentials, and an error from a provider call can quote them: the console's log records only an error's class for that reason (review R71-3).

## Decision

- **Off unless configured.** `sentry-ruby` and `sentry-rails` are set up only when `SENTRY_DSN` is set (`console/config/initializers/sentry.rb`), so never in development, test or CI. Kamal gives `SENTRY_DSN` to both roles as a secret, only when the Deploy workflow has it. The release is `APP_REVISION` (the deployed commit); the environment is `SENTRY_ENVIRONMENT` or the Rails environment.
- **Errors only.** No tracing, profiling, logs, local variables or source lines (file, line and method only).
- **What is sent.** Unhandled request and job errors (sentry-rails), and errors the console handles itself through `Rails.error.report`: a run that fails on an unexpected error, alert mail that can't be sent, an integration test that stops on an unexpected error, and a follow-up run (instance refresh, fleet host retire) that can't be started.
- **Standard scrubbing, messages withheld.** `send_default_pii` is off, so no IP address, cookies, request body, query string or user details are sent; request headers are, with credential and address headers filtered. The context a `Rails.error.report` call gives is filtered with `config.filter_parameters`, like the log. In addition, every exception's message is replaced with "(message withheld)" before sending: Sentry gets the class and the backtrace, the same as the log. This goes past the owner's standard scrubbing only as far as the console's existing rule requires.
- **Capped per kind.** `ErrorReportLimit` (Sentry's `before_send`) sends at most 10 events of one kind an hour, and 30 a day, per process, keyed by the error class and the first frame in the app, so one noisy error can't use up the quota every app shares.

## Consequences

- The console needs outbound HTTPS to Sentry. Events are sent from Sentry's background thread, never delaying a request or a run.
- Without messages, an event says what failed and where, not why; the run log and the server log have the rest.
- Past the monthly quota, Sentry drops events until it resets. The cap bounds one kind of error in one process to about 900 a month; several noisy kinds at once can still reach the quota.
- `spec/config/sentry_spec.rb` locks the data-collection settings, so an upgrade of the gem that changed its defaults fails the suite.
