# RAILS-CREATE: a tenant with several rails

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md), proposed. The screens, the questions for the owner and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Waiting for his approval; nothing is built.

## What it adds

- **Create tenant** with checkboxes, Protected chosen at first. "What this creates" follows them. A posture with no networks left can't be chosen, and says so.
- **The two changes** for all rails, the assignments one after another, and a rail that isn't ready beside others that are.
- **The openings,** Expose and Remove as changes where they open or close something, and their approval.
- **The tenant's page,** the Access tab's rail for a source and for an outbound rule, what a service must reach by rail, and Request instance's choice, Protected at first when there is one. Moving in from another tenant picks a rail.
- **Lists and the Overview** show a tenant with several rails once, with its postures in words.
- **Deleting** a tenant with several rails.

## Done when

- A tenant with three rails is made with as many approvals as one with one rail, and one rail's refused assignment leaves the others usable.
- From each rail, every exposed and unexposed port of each other rail is tried: only the two directions work, and only on exposed ports.
- A plan that makes any opening the approval doesn't list is refused.
