# RAILS-MOVE: an instance moves between its tenant's rails

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md). The screens, the owner's answers and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Approved by the owner on 2026-12-28; nothing is built yet.

## What it adds

- **Rail** on an instance's Settings, only when the tenant has several.
- The move, its holds, its steps and Try again, as ADR 0026 section 9 has them.
- **What the instance's services must reach** from the new rail, listed and allowed in the same change (SERVICE-REACH).

- **The order:** close what no longer holds, the card, the restart, DNS, then open what is new. A stale address never gets a new opening.
- **A port open to the internet stops the move** until it is removed.
- **For 10 minutes nothing new goes on the rail it left.**
- **The approval says** that connections may fail for some minutes.

## Done when

- The plan may change only the instance's network card, then only its record's address. Anything else is refused.
- Nothing new is open before the instance has its new address and OPNsense knows it.
- A failure after each step is tried again from that step.
- An instance with a volume and PostgreSQL moves each way and keeps its data, name and backups.
