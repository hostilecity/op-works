# RAILS-CREATE: a tenant with several rails

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md). The screens, the owner's answers and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Approved by the owner on 2026-12-28; built (branch `rails-create`).

## What it adds

- **Create tenant** with checkboxes, Protected chosen at first. "What this creates" follows them. A posture with no networks left can't be chosen, and says so.
- **The two changes** for all rails, the assignments one after another, and a rail that isn't ready beside others that are.
- **The openings,** Expose and Remove as changes where they open or close something, and their approval.
- **The tenant's page,** the Access tab's rail for a source and for an outbound rule, what a service must reach by rail, and Request instance's choice, Protected at first when there is one. Moving in from another tenant picks a rail.
- **Lists and the Overview** show a tenant with several rails once, with its postures in words.
- **Deleting** a tenant with several rails.
- **Ready is said of a rail,** so a stuck one stops neither the tenant's others nor another tenant from being made. When it becomes ready later, its change lists what it opens.
- **A port shows as exposed once its change is applied,** as pending before, and not at all after a reject.
- **Open connections are cleared** when a rule is closed, or the approval says that they last.
- **A runner in Public** deploys to an app that exposes 22. The runner's guide says so, and that 22 is then open to the whole public rail.

## Done when

- A tenant with three rails is made with as many approvals as one with one rail, and one rail's refused assignment leaves the others usable.
- From each rail, every exposed and unexposed port of each other rail is tried: only the two directions work, and only on exposed ports.
- A plan that makes any opening the approval doesn't list is refused.

## Built, and what differs

- **A tenant made from now on has rows of its own in `tenant_rails`** (`tenants.railed`), and those are what counts. Its first rail is also written to the tenant's old columns, by `Tenant#write_rail!` alone. Today's tenants keep their columns and their bare key.
- **An opening is in the change, not in a table.** `RailOpenings` works out what a tenant's exposed ports open, and the change that asks for it lists the ids. The plan may make no other.
- **Public with Private is refused until RAILS-WALL is on main:** the console looks for the module's `wall` rule there before it opens change 1.
- **Open connections.** The worker asks OPNsense for its states before the approval is shown, and the approval says what follows: that they are ended too, or that they stay open until they end. If ending them fails after the apply, the change says that they may still be open.
  - It takes the privilege **Diagnostics: Show States** on the OPNsense key, which also lets the key end every state. The console doesn't ask for it. Without it everything works, and connections last.
  - OPNsense's own "kill states" drops the `/` and `:` of what it is asked for, so it can't tell a port or a network. The states are listed and ended one by one.
  - What an outbound rule led to isn't known, so what it opened lasts, and the approval says so. A port closed in the same change is ended.
  - What another rule still lets in to the same port isn't ended.
- **A port that waits for its approval** shows as pending, and one that was refused can be asked for again.
- **"You can add a rail later"** is not on Create tenant yet: it comes with RAILS-ADD-DROP.
- **A database on a private rail can't be used from another instance yet:** the postgres role publishes no port. That is POSTGRES-LISTEN's.

What only the homelab can prove is in [TENANT-RAILS](tenant-rails.md#on-the-homelab).
