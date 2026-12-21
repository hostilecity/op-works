# KEA-MATCH-MAC: tenant Kea subnets match on MAC address only

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-7.2. Decisions: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) section 7, [ADR 0017](../../decisions/0017-persistent-volumes.md) (console-assigned MAC addresses).

## Decision (owner, 2026-12-21)

Kea on tenant subnets matches clients on their MAC address only, with client-ID matching off, so a rebuilt instance keeps its lease. It is built in a small pull request of its own, after VOLUME-REBUILD's.

## Why

A rebuild keeps the instance's static MAC address, but the new machine has a new machine ID, and so may send a new DHCP client ID. With client-ID matching on, which is the provider's default (`match_client_id = true`) and what `modules/tenant` had before this, Kea can take it for a new client and give it another address. The legacy subnets, set up by hand, have it off already ([the Kea runbook](../../runbooks/dhcp-kea.md)).

## Scope

- `modules/tenant`'s `opnsense_kea_subnet` sets `match_client_id = false`, with a test. The plan changes only the tenants' Kea subnets, in place.
- An existing instance's first rebuild still changes its MAC address, so its address may still change that one time.
