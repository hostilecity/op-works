# P1-INTEGRATIONS: integrations and encrypted credentials

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.5, NFR-1, AC-1.3).

## Context

[ADR 0003](../../decisions/0003-web-and-worker-split.md). NFR-1 sets the least-privilege scopes for each provider.

## Scope

- Integrations: vSphere, GitHub (fine-grained token or app, this repository only), Cloudflare (zone-limited token), GCS state bucket, fleet-cmdb; backup targets arrive in Phase 5.
- Encryption key present only in the worker's environment.
- Show last successful check and credential age.

## Acceptance criteria

- [ ] The web container's configuration contains no provider credential or decryption key (AC-1.3, spec).
- [ ] Each integration's test reports success or the exact failure, and a credential is never sent back to the browser.
