# DHCP-KEA: move OPNsense's DHCP from ISC to Kea

Implementation details for the GitHub issue with this key. Requirements: FR-6.7. Decision: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) section 7. Found by ACCESS-SEGMENTS-SPIKE (#176).

## Why

Kea can't run beside ISC on this firewall: ISC's dhcpd listens on `*:67`, so Kea fails to open its socket ("Address already in use") whatever interfaces each serves. Tenants need Kea, since the provider manages Kea and not ISC. ISC is also end of life in OPNsense and is removed in 27.7 (July 2027). The owner chose (2026-12-11) to move every interface to Kea before the first tenant.

## Scope

A hand change on the firewall, done by the owner in one quiet window from a runbook (`docs/runbooks/dhcp-kea.md`). Nothing in Terraform: Kea for the existing interfaces stays outside it, like the interfaces themselves (proposed, ADR 0021).

1. **Inventory ISC**, per interface: platform (`lan`, `10.27.0.0/24`), public, private, cameras (VLAN 70) and Wi-Fi (VLAN 140). Record each range, gateway, DNS servers, domain, lease time, other options, and every static mapping (MAC, address, hostname). Export the config first (**System → Configuration → Backups**).
2. **Build Kea** with the service off: one subnet per interface with the same range and options, and a reservation for every static mapping. Kea matches reservations by MAC; turn off client-id matching so a client that sends one still gets its reserved address.
3. **Cut over:** turn ISC off on every interface, then turn Kea on with all five interfaces in its list. Check `sockstat` shows only Kea on port 67.
4. **Check,** per interface: a client renews and keeps its address (a reserved host gets its reservation); the console, lb and fleet-cmdb keep their addresses; cameras and Wi-Fi clients reconnect; DNS names from DHCP still resolve if Unbound registered ISC leases (record whether Kea's leases are registered, and what replaces it if not).
5. **Rollback,** if any check fails: turn Kea off and ISC back on. ISC's settings are untouched by the move, so this restores the old state.
6. **Afterwards:** remove ISC's settings and plugin once Kea has run a full lease time without trouble.

## Edge cases

- **Leases aren't carried over.** Clients keep their addresses by renewing them; Kea will offer the same address if it's free in its new pool. Reserved hosts are safe; others could, rarely, change address.
- **A static mapping outside the range.** Kea allows reservations outside the pool within the subnet; keep them there.
- **Cameras' and Wi-Fi's options** (an NTP server, a captive portal, anything ISC sends): carry them over exactly.

## Test notes

- The runbook records the inventory, the time the window took, and each check's result on the issue.
