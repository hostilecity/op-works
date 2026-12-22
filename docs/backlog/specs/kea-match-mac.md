# KEA-MATCH-MAC: tenant Kea subnets match on MAC address only, and keep the options they are given

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-7.2. Decisions: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) section 7, [ADR 0017](../../decisions/0017-persistent-volumes.md) (console-assigned MAC addresses).

## Decision (owner, 2026-12-21)

Kea on tenant subnets matches clients on their MAC address only, with client-ID matching off, so a rebuilt instance keeps its lease. It is built in a small pull request of its own, after VOLUME-REBUILD's.

## Why

A rebuild keeps the instance's static MAC address, but the new machine has a new machine ID, and so may send a new DHCP client ID. With client-ID matching on, which is the provider's default (`match_client_id = true`) and what `modules/tenant` had before this, Kea can take it for a new client and give it another address. The legacy subnets, set up by hand, have it off already ([the Kea runbook](../../runbooks/dhcp-kea.md)).

## Options OPNsense filled in by itself

Found on 2026-12-22, on the first tenants created after CHANGE-PAGE: every new tenant's second change also listed `domain_name <the firewall's domain> → none` and `ntp_servers <gateway> → none` for each existing tenant, and an apply didn't end it.

The provider's `auto_collect` is on by default. With it on, OPNsense's `KeaDhcpv4::setNodes` fills in a subnet's gateway, DNS and time server, and from 26.7.11 its domain name, whenever Kea's settings are saved. The worker saves them for each new tenant, to add its interface to Kea's list. Terraform wants the values the module leaves out to be empty, so the next plan removes them, until the next tenant.

It is the same resource, so it is fixed here, with one apply for both: `auto_collect = false`, and `ntp_servers` written out beside `routers` and `dns_servers`, since OPNsense no longer fills it in. `domain_name` stays unset. Up to 26.7.10 Kea then gives out the firewall's domain name anyway; from 26.7.11 it gives out none, so a tenant's instances have no search domain from DHCP.

None of the modules' other OPNsense resources has this: 26.7.11's models for filter rules, port forwards, aliases and VLAN devices fill nothing in when they are saved, and the provider itself ignores the name OPNsense gives a VLAN device.

## Scope

- `modules/tenant`'s `opnsense_kea_subnet` sets `match_client_id = false`, `auto_collect = false` and `ntp_servers`, with tests. The plan changes only the tenants' Kea subnets, in place.
- A new tenant's change says the time server in its address range's row; the two switches are harmless settings, each with its reason (`Runs::ChangeSummary::Harmless`).
- An existing instance's first rebuild still changes its MAC address, so its address may still change that one time.
