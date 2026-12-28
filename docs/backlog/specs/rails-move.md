# RAILS-MOVE: an instance moves between its tenant's rails

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md), proposed. The screens, the questions for the owner and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Waiting for his approval; nothing is built.

## What it adds

- **Rail** on an instance's Settings, only when the tenant has several.
- The move, its holds, its steps and Try again, as ADR 0026 section 9 has them.
- **What the instance's services must reach** from the new rail, listed and allowed in the same change (SERVICE-REACH).

## Done when

- The plan may change only the instance's network card, then only its record's address. Anything else is refused.
- A failure after each step is tried again from that step.
- An instance with a volume and PostgreSQL moves each way and keeps its data, name and backups.
