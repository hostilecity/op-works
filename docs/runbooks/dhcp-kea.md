# Move OPNsense's DHCP from ISC to Kea (DHCP-KEA, #209)

This runbook moves every OPNsense interface's DHCPv4 from ISC to Kea in one window. The interfaces are protected (`lan`), public, private, cameras and Wi-Fi. It follows `docs/backlog/specs/dhcp-kea.md`, and the reasons are in ADR 0021 section 7:
- Kea can't run beside ISC on this firewall, since both need port 67.
- Tenants need Kea.
- ISC is removed in OPNsense 27.7.

You do the whole move by hand in the GUI. Terraform and the console never touch these interfaces' DHCP.

**What could go wrong:** a VM's address changes. Every op-works VM gets its address by DHCP, and its DNS record holds the address it had at its last apply. If the console, lb, fleet-cmdb or an app VM comes back with a new address, its name points at the old one: deploys, Kamal, SSH from the worker, OPNsense host aliases and the console itself can break. So every VM gets a Kea reservation for its current address before the switch (step 4). Cameras and Wi-Fi clients changing address is harmless unless something points at a camera's address, and step 2 covers that.

**Timing:** about an hour of preparation the day before, plus a 30–45 minute window. Some steps happen a day ahead:

| When | Steps |
|---|---|
| A day ahead | 1–3: back up, list what ISC does, shorten its lease time |
| The window | 4–9: build Kea, switch, check |
| A day or two after | 10: lease time back up, remove ISC |

## Before you start

- **Access:** be on the VPN, or on the home LAN with the WAN admin rule, from a wired machine or one with a fixed address: a Wi-Fi client (VLAN 140) depends on DHCP. Neither depends on DHCP, so you can't lock yourself out. Keep a second way in anyway, such as the OPNsense console or a laptop with a static address on the protected network (`10.27.0.0/24`, outside the pool).
- **The console's own runs** use the protected network. Don't start changes in the console during the window. Pick a time away from the weekly image build and its test boot, which get DHCP on the protected network.
- **The spike is gone:** there should be no `t_scratch` or `api_test` interfaces in **Interfaces → Assignments**, and no VLAN devices 2701–2702 in **Interfaces → Devices → VLAN**. Kea should be disabled with no subnets (**Services → Kea DHCP → Kea DHCPv4**). The spike left it that way.

## A day ahead

### 1. Back up the configuration

Go to **System → Configuration → Backups** and download a backup. Leave encryption off for the step 2 script, and delete the file when the move is done: it contains password hashes and keys.

Step 4 takes a second backup at the start of the window. That one is the restore point.

### 2. List what ISC does

In the repo:

```sh
python3 -I docs/runbooks/dhcp-kea/inventory.py ~/Downloads/config-OPNsense-*.xml > ~/isc-inventory.md
```

It reads only the interface and ISC DHCP sections of the backup. For each interface it prints the range, lease times, gateway, DNS, domain, NTP, custom options and every static mapping. Keep `isc-inventory.md` open: steps 4 and 5 copy from it. If an interface shows a setting under `other:`, it's one the script doesn't know. Read it in the ISC page and carry it over in step 5. Three need a decision before the window:

- **Deny unknown clients:** Kea in OPNsense has no such switch. Give that interface's Kea subnet no pool, only reservations, so unknown clients get nothing, as before.
- **`staticarp`** (static ARP entries for the mappings): Kea has no equivalent. Either accept losing it, or add the entries by hand.
- **A mapping with no MAC** (client ID only): reserve it by client ID in Kea, or check it by hand after the switch.

Masked values (`(masked)`) are keys, such as a DDNS key. Copy them from the GUI if you need them.

Then record two things the backup can't show you:

- **Live leases:** on **Services → ISC DHCPv4 → Leases**, note the MAC and address of every op-works VM on the protected, public and private networks that has no static mapping. The console's **Instances** page lists them, and so does ESXi (each VM's **Summary** shows its MAC and address). These get reservations in step 4.
- **DNS from DHCP:** on **Services → Unbound DNS → General**, note whether **Register ISC DHCP4 Leases** and **Register DHCP Static Mappings** are on. Then check whether anything resolves a name that only exists because of them: try `dig <host>.<your domain> @10.27.0.1` for a few devices. op-works' own names (`*.hostilecity.net`) are in Cloudflare, not Unbound, so they don't depend on this.
  - If both are off, nothing changes.
  - If either is on, look on the same page for an option to register Kea's leases or reservations. If there is one, turn it on in step 7. If not, add an Unbound host override (**Services → Unbound DNS → Overrides**) for each reserved host whose name you need. Write the list now.

### 3. Shorten ISC's lease time

For each interface in **Services → ISC DHCPv4**, set **Default lease time** to `300` (5 minutes) and **Maximum lease time** to `600`, and save. Keep the old values: they're in `isc-inventory.md`.

This matters because Kea starts with no record of ISC's leases. A client that holds an ISC lease asks to renew it, and Kea grants it if the address is free in its pool. But until every client has renewed, Kea could also offer a still-held address to someone else. With short leases, every client has renewed within minutes of the switch. Wait at least the old maximum lease time (it's in the inventory, often a day) before the window, so every client is on a short lease.

## The window

### 4. Back up again, and build Kea's reservations list (on paper)

Download a second backup (**System → Configuration → Backups**). This is the restore point: it has the short lease times, so a restore can't bring back long ISC leases over addresses Kea handed out.

Check step 2's live leases again on **Services → ISC DHCPv4 → Leases** and on the console's **Instances** page: a VM made or rebuilt since then has a new MAC or address. Then, from `isc-inventory.md` and the live leases, list for each interface every host that must keep its address:

- every ISC static mapping (MAC, address, hostname);
- every op-works VM: console, lb, fleet-cmdb, runner, app VMs, anything else on the protected, public or private networks.

### 5. Build Kea, still disabled

Go to **Services → Kea DHCP → Kea DHCPv4**. Field names may differ a little on 26.7.

**Subnets tab:** add one subnet per interface:

| Field | Value |
|---|---|
| Subnet | the interface's network, e.g. `10.27.0.0/24` |
| Pools | ISC's range as `from - to`, e.g. `10.27.0.100 - 10.27.0.199`, plus any additional pools the inventory lists. None if ISC denied unknown clients |
| Match client-id | **off**, so two VMs cloned from one image (same machine ID, so the same client ID) don't take each other's leases |
| Auto collect option data | on, which fills the gateway and DNS from the interface |
| Routers, DNS servers, domain name, domain search, NTP servers | only where ISC set something other than the interface defaults (see the inventory) |
| Other options | any custom option ISC sent (option numbers in the inventory) |
| Description | the interface's name, e.g. `PROTECTED` |

Set the lease time to `300` here too, under **Settings**, as **Valid lifetime**, until step 10.

**Reservations tab:** add every host from step 4: subnet, address, MAC, hostname and description. A reservation may sit outside the pool but must be inside the subnet. Keep ISC's static mapping addresses where they are.

**Settings tab:** select all five interfaces under **Interfaces**, and keep **Enabled** off for now. Turn on **Firewall rules** (the automatic rules that let DHCP in), leave **Dhcp socket type** on raw, and leave **High Availability** unconfigured. The spike left them that way. Save, but don't apply or enable yet.

### 6. Switch over

Do this in one go:

1. Under **Services → ISC DHCPv4**, untick **Enable** on each interface and save. ISC keeps its settings, which is what makes rollback quick.
2. Under **Services → Kea DHCP → Kea DHCPv4 → Settings**, tick **Enabled** and **Apply**.
3. Check that only Kea is listening, from **Interfaces → Diagnostics → Netstat** (or `sockstat -4 -l | grep ':67'` on the firewall's shell): you should see `kea-dhcp4` on port 67 and no `dhcpd`.

If Kea doesn't start, open **Services → Kea DHCP → Log File**. "Address already in use" means ISC is still running on some interface: untick it there, then apply Kea again.

### 7. DNS registration

If step 2 found Unbound registering ISC leases, either turn on the Kea option you found or add the host overrides you listed. Apply Unbound.

### 8. Check

Within 5–10 minutes every client has renewed against Kea. Check:

- **Leases:** **Services → Kea DHCP → Leases DHCPv4** fills up on all five interfaces. Every reserved host has its reserved address.
- **op-works VMs:** each VM on the console's Instances page still has the address in its DNS record:
  ```sh
  dig +short console-vm.hostilecity.net lb.hostilecity.net fleet-vm.hostilecity.net
  ```
  Each VM's DNS name is on its instance page (`<name>-vm` for console-made VMs).
  Compare with the leases page. Open the console, and run **Check** on one instance: it uses SSH from the worker, which proves the protected network and the VM's address.
- **A fresh client:** on each network, a device that had no lease (toggle Wi-Fi on a phone, or `sudo networkctl renew <interface>` from a test VM's console, not over SSH) gets an address from the pool, the right gateway and DNS.
- **Cameras:** they reconnect and your recorder or app sees them.
- **No duplicates:** OPNsense's log (**System → Log Files → General**) and Kea's log show no address conflicts. A device that went offline, or two devices with the same address, means rolling back.
- **Names:** anything from step 2 that resolved through Unbound still resolves.

### 9. If a check fails: roll back

1. **Services → Kea DHCP → Kea DHCPv4 → Settings:** untick **Enabled**, then **Apply**.
2. **Services → ISC DHCPv4:** tick **Enable** on each interface, then save.
3. Check `sockstat -4 -l | grep ':67'` shows `dhcpd` and no `kea-dhcp4`.
4. Clients renew within 5 minutes, because ISC still has the short lease time. ISC doesn't know about the leases Kea handed out, so it may offer one of those addresses to another client. Keep the short lease time until every client has renewed.

If the GUI itself is unreachable, restore step 4's backup: from **System → Configuration → Backups** once you're back in, or from the firewall's console menu, which restores from the firewall's own configuration history. There, pick the entry from just before step 6.

Record what failed on #209, and leave Kea's settings in place for the next try.

## A day or two after

### 10. Lease time back up, then remove ISC

Once Kea has run a day with nothing missing:

1. Set Kea's **Valid lifetime** back to ISC's old default lease time, from the inventory.
2. Remove ISC's per-interface settings. Before removing the ISC plugin itself (**System → Firmware → Plugins**, `os-isc-dhcp` or similar), check that **Services → ISC DHCPv6** and **Router Advertisements** are unused, since the plugin may carry them too. Move them first if they're in use.
3. Delete the backup and `isc-inventory.md` from your machine.

### Record on #209

- the inventory's counts: interfaces, static mappings, reservations added;
- how long the window took;
- each check's result;
- whether Unbound registers Kea's leases on 26.7, and what replaced it if not.

ACCESS-SEGMENTS (#177) can start once this is done.
