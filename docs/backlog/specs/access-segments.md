# ACCESS-SEGMENTS: tenants, one VLAN and /28 per project

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-6.6, AC-6.5, OQ-9. Decision: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md). Builds on ACCESS-SEGMENTS-SPIKE.

## Scope

- **Mockups first.**
  - A Tenants page (the projects list renamed), showing each tenant's posture, VLAN, /28 and VM count against 13, plus a "Legacy" badge.
  - Create tenant: name, posture and the plan.
  - The paused change request with the owner's assignment step.
  - On a legacy VM's page, "Move to tenant VLAN".
  - Grant forms with tenant sources and the "already allowed inside this tenant" message.
- **`config/console.yml`:** the three pools (`10.28.0.0/16`, `10.27.0.0/16`, `10.29.0.0/16`), each with its legacy /24, the VLAN ID range trunked by the spike, and the uplink's parent interface on OPNsense.
- **`Tenant`** (the project record gains): posture, VLAN ID, /28, state (`legacy`, `creating`, `awaiting_assignment`, `ready`). Allocation picks the next free /28 from `.1.0/24` onward and the next free VLAN ID, under a lock.
- **Change kind `tenant`,** in the network project plus a host-level root for port groups (`tf-config/projects/host/`, its own state):
  1. Port group `t_<tenant>` with the VLAN ID, and the OPNsense VLAN device.
  2. Pause in `awaiting_assignment`: the run's page shows the exact assignment (device, `t_<tenant>`, gateway address, /28).
  3. "I've assigned it" makes the worker read `Interfaces/Overview`; it refuses until the interface exists, is enabled and has the right address.
  4. Kea DHCPv4 subnet, the tenant alias (its /28), posture rules, the baseline and a block rule last on the interface.
- **VM requests** for a tenant that isn't `ready` are refused with a link to it. `modules/placement` and `InstanceFile` take the tenant's port group; legacy projects keep their network's.
- **Grants** (modules/access):
  - Sources are a tenant alias, a legacy network or the internet; the target is a VM's host alias and ports.
  - The rule goes on the source's interface.
  - A posture refuses sources it doesn't accept (ADR 0021 section 2).
  - `same_tenant?` gives no rule and the message. `same_network?` stays for legacy networks.
  - Existing instance-sourced grants from legacy VMs keep working until their VM moves.
- **Move to tenant VLAN** on a legacy VM: a change request on the VM's project that changes its port group in place. It lists every place known to hold the address: fleet-cmdb's host record, SSH known_hosts, Kamal hosts, and the GitHub variables `TRUSTED_PROXIES` and `IMAGE_BUILD_HTTP`. It waits for the new DHCP address before marking the move done. The console VM is refused.
- **The platform tenant** adopts protected's legacy /24 as its VLAN (an exception to the /28), so the console and lb never move. The runner becomes a `ci` tenant on protected.
- **The ESXi integration check** allows `Host.Config.Network` and nothing else under `Host.Config.*`.

## Edge cases

- **Pools or VLAN IDs used up:** creating a tenant is refused with the reason. A pool grows by its next /24 automatically, up to its /16.
- **A full tenant** (13 VMs): requests are refused, naming the limit.
- **The owner never assigns the interface:** the run stays paused. Cancelling it removes the port group and VLAN device by Terraform.
- **Assignment done wrong** (another name or address): verification names what differs and stays paused.
- **Deleting a tenant** needs it empty. The change request pauses for the owner to delete the assignment, then removes the device and port group.
- **A posture change** is a move of every VM to a new /28 in another pool, one change request per VM, after the new tenant VLAN is ready.
- **Legacy VLANs** are never touched by Terraform. Retiring one is the owner's, once empty.
- **The uplink isn't trunked** for a new VLAN ID: verification succeeds in OPNsense but the first VM gets no DHCP lease, and the run's page names the trunk as the likely cause.
- **Lock-out guard:** no change may cut the platform tenant from OPNsense's API, GitHub or the state bucket.

## Test notes

- Specs: allocation (next free, exhausted, growing to the next /24), the change kind's states and verification, posture source checks, `same_tenant?`, the move's address list, and the refusal for the console VM.
- AC-6.5 recorded on the homelab with two real tenants.
