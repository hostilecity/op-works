# RAILS-ADD-DROP: add a rail, or drop an empty one

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md), proposed. The screens, the questions for the owner and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Waiting for his approval; nothing is built.

## What it adds

- **Add a rail** and **Drop** on the tenant's Settings, with their approvals. Both lists say what opens or goes.
- Every refusal of ADR 0026 section 8, in the button's place.

## Done when

- A one-rail tenant gets a second rail with no change planned for its first, its instances or its state addresses.
- A rail is dropped and made again, and its VLAN and /28 are free in between. The rail with the bare key too.
- One with an instance, one that another tenant's rule comes from, and the last one can't be dropped.
