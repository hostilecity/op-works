# DNS-TTL: an instance's DNS record lives 5 minutes

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md) section 9. Nothing is built.

OPNsense follows an instance by its DNS name. With a record that lives an hour, its rules can point at an address the instance left an hour ago.

## What it changes

`ttl` in `modules/vm`, from 3600 to 300. Every tenant's root then plans an update of each instance's record, and nothing else.

## Done when

- Each root's plan updates only the records' `ttl`.
- On the homelab, OPNsense has an instance's new address within 10 minutes of its record changing.
