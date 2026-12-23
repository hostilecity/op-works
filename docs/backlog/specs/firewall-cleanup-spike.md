# FIREWALL-CLEANUP-SPIKE: inventory OPNsense's rules and aliases and list what can go

Implementation details for the GitHub issues FIREWALL-CLEANUP-SPIKE (the inventory and the approved list) and FIREWALL-CLEANUP (the removal window, scope 3). Requirements: FR-6.7. Owner, 2026-12-15: OPNsense has collected hand-made rules over the homelab's life (legacy /24 rules, the runner's hand-written rules, test VLANs, ISC-era leftovers), and tenants plus ACCESS-V3 part 2's postures should replace many of them. This spike goes with part 2.

## Scope

1. **Read only, run by the owner.** A script in `docs/runbooks/firewall-cleanup/` (like `docs/runbooks/dhcp-kea/inventory.py`), run from the owner's laptop, never console code: ADR 0016 keeps hand-made rules out of the console. With the admin key it lists through the API:
   - filter rules on every interface (the new rules API and, if this OPNsense still has any, the legacy rules page's rules), with sequence, interface, source, destination, ports, action, description and whether they're enabled;
   - NAT port forwards and outbound NAT;
   - aliases, with type and content;
   - interfaces and their assignments, and Kea's subnets.
   It writes a Markdown table to a git-ignored folder and prints no keys or secrets. It changes nothing. Rules the API doesn't expose (legacy, non-MVC rules on this version) come from a config backup the owner downloads, of which the script reads only the `<filter>`, `<nat>` and alias sections, as `inventory.py` reads only `<interfaces>` and `<dhcpd>`: password hashes, keys, VPN and API secrets in the rest of the file are never parsed or printed.
2. **Classify each rule and alias:**
   - **console-managed:** `opw_` aliases and rules made by the network project. Left out of the cleanup: Terraform owns them.
   - **replaced:** hand-made rules a tenant's built-in rules or an access grant now cover, or will once part 2's postures land (for example the runner's hand-written rules in `docs/runbooks/runner-vms.md`, legacy /24 rules for VMs that have moved).
   - **stale:** rules and aliases for things that are gone: the scratch tenants of `docs/runbooks/tenant-spike.md` and their interfaces, if any remain (confirmed stale when no assignment, Kea subnet or VM uses them; tenant shadetree is opt5 now, so match by description and VLAN, not by opt number), ISC-era DHCP rules, retired VMs, disabled rules, duplicates, aliases nothing uses.
   - **keep:** what still has a job (the WAN admin access, VPN, home Wi-Fi and cameras, anything with no replacement yet), with why.
   For each replaced or stale entry, say what depends on it and how to check nothing breaks. "Replaced" is judged after ACCESS-V3 part 2 is applied, so the spike waits for it.
3. **The cleanup window (FIREWALL-CLEANUP)**, once the owner approves the list: a config backup first, whose restore is the rollback; remove in the order the list gives; after each group, these checks, recorded on the issue:
   - each app loads through the tunnel (staging, production, fleet, homealert, the console);
   - SSH from the worker to one VM per tenant;
   - a Kamal deploy dry run (`kamal deploy --dry-run` or the deploy workflow's check job) for shadetree;
   - a backup of one database;
   - `getent hosts github.com` from a tenant VM and from inside its app container.

## Notes

- The console's design says hand-made rules are never read or changed by the console (ACCESS-POLICIES): this spike reads them once, by hand, from the owner's laptop; it doesn't add that to the console.
- The script is `docs/runbooks/firewall-cleanup/inventory.py`; its first lines say how to run it. From OPNsense 26.7's source: the API lists the old rules page's enabled rules but not its disabled ones, and never lists the old outbound NAT page's rules, so those two come from the backup.
- This repository and its issues are public, and the inventory shows how the network is protected. Before any of it goes on the issue, the owner decides what may: for example only the decisions, without addresses and ports.
