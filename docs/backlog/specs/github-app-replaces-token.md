# GITHUB-APP-REPLACES-TOKEN: the GitHub App replaces the fine-grained token for the infrastructure repository's work

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.5, NFR-1). Decision: [ADR 0003](../../decisions/0003-web-and-worker-split.md) (the GitHub App amendment). Mockup: [`integrations-github-app.html`](../../mockups/console/integrations-github-app.html). Follows [RUNNER-REGISTRATION-SCOPE](runner-registration-scope.md), which adds the app.

## The owner's decision (2026-12-19)

The console uses one GitHub App integration. RUNNER-REGISTRATION-SCOPE uses it for runner registration and the account and repository dropdowns; this later, separate step moves the infrastructure repository's work onto it too, and the fine-grained token goes.

## What moves

- **The infrastructure repository** is whichever repository the operator configures on the GitHub integration (`owner/name`), not a fixed one.
- The worker's clone of `main` and its pushes (ADR 0012's repository credential), opening and updating pull requests, and reading workflow runs and check results use an installation token for that repository only, minted per use and narrowed to the permissions the use needs (Contents and Pull requests, Read and write, for pushes and pull requests; Actions and Metadata, Read, for CI reads). As today, the token goes in the environment as an HTTP header, never on a command line or in a log.
- The integration's check covers these permissions on the infrastructure repository.
- Once nothing reads the fine-grained token, its integration, its check and its expiry warning are removed.

## Out of scope

Anything about runners (RUNNER-REGISTRATION-SCOPE).
