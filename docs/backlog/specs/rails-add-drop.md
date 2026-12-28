# RAILS-ADD-DROP: add a rail, or drop an empty one

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md). The screens, the owner's answers and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Approved by the owner on 2026-12-28; nothing is built yet.

## What it adds

- **Add a rail** and **Drop** on the tenant's Settings, with their approvals. Both lists say what opens or goes.
- Every refusal of ADR 0026 section 8, in the button's place.

- **A drop marks its rail when it is proposed:** nothing new goes onto it, and all is checked again before the merge.

## Done when

- A one-rail tenant gets a second rail with no change planned for its first, its instances or its state addresses.
- A rail is dropped and made again, and its VLAN and /28 are free in between. The rail with the bare key too.
- One with an instance, one that another tenant's rule comes from, and the last one can't be dropped. Nor can an instance be requested onto a rail whose drop is open.
