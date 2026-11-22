# P0-APP-CONFIG-OUT: Move Shadetree's app config to the Shadetree repository

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-0.5, AC-0.5).

## Context

[ADR 0010](../../decisions/0010-one-terraform-root-per-project.md): application config lives with the application. In this repository today: `tf-config/shadetree_ses.tf` (SES configuration set and identities, IAM user, policy and SMTP access key, DKIM, MAIL FROM, SPF and DMARC records), `tf-config/shadetree_email.tf` (email routing, the support-email Worker script and its SPF record), and `cloudflare-workers/shadetree-support-email/`.

## Scope

- Shadetree PR: a Terraform root (for example `infra/`) with those resources, its own state (its own prefix or bucket), the Worker's source, and a README section on running it locally. No CI applies it.
- Move state with `terraform state mv` between pulled copies, as in [P0-STATE-SPLIT](p0-state-split.md). The SMTP access key keeps its secret only if it moves by state; otherwise rotate it (create a new key in the new root, update the app's SMTP password, delete the old key).
- op-works PR: delete the files and the `aws` provider, and record in the README where the config went.
- Apply in order: Shadetree's root takes the state first, then op-works removes the files; both plan to no changes.

## Acceptance criteria

- [ ] The Shadetree repository's new root plans with no changes, and this repository plans with no SES, email-routing or Worker resources (AC-0.5)
- [ ] Mail from Shadetree production and staging still sends, and mail to the support address still routes, after the move
