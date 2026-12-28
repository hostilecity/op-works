# RAILS-WALL: public never reaches private, whatever else allows it

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md) section 4. What must be tried on the homelab is in [TENANT-RAILS](tenant-rails.md). Nothing is built.

Time, the baseline and an outbound rule to an alias all come before the block of private ranges, so a public tenant can reach a private address today. This closes that before a tenant can have both rails.

## What it adds

In `modules/tenant`, for the tenants that exist and every later rail:

- **On a public rail, a block of the private pool,** at 4105: after DNS, before everything else.
- **On every rail, time to its gateway,** and then to anywhere but the tenants' three pools.

The pools are aliases of the console's own, made once in the network project from the pools in `config/console.yml`.

It has a plan of its own that adds and changes rules for all of today's tenants. It is applied apart from TENANT-RAILS, whose plans are empty.

## Done when

- The plan only adds those rules and changes the time rules' destination.
- On the homelab a public tenant can't reach a private address on any port, an alias that holds one included.
- Every tenant's instances still keep time, Debian's and Ubuntu's.
