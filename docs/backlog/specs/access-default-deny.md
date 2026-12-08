# ACCESS-DEFAULT-DENY: default deny on protected and private, with a baseline

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.6, OQ-9). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- **Baseline.** Generated `tf-config/projects/network/baseline.tf`: DNS to OPNsense, each family's time source (Debian's pool for `systemd-timesyncd`; Ubuntu's NTS hosts on UDP 123 and TCP 4460, plus any bootstrap server, from UBI-SPIKE), the package mirrors, the fleet agent's API, and the console VM's route to OPNsense's API and GitHub. Shown read-only on each Access tab.
- **Switch-over, per network.** A change request whose plan lists every flow the grants and baseline allow on that network, then a block rule last on its interface. The owner removes OPNsense's hand-made pass rules for that network; the console never touches them.
- **Lock-out guard.** The plan refuses a switch that would cut the console VM from OPNsense's API, GitHub or the state bucket.
- **Same network.** Enforced by OPNsense only (owner, 2026-12-08): no firewall rules inside VMs or Docker are generated from grants, and the images' static nftables baseline stays as it is. Protected and private get one VLAN per project (FR-6.7), so traffic between projects routes through OPNsense and grants decide it; VMs in the same project share a segment and reach each other freely. (OQ-9, FR-6.7) This issue builds on ACCESS-SEGMENTS: the block rule goes last on every segment's interface of the network being switched, and the baseline applies to each segment.
- **Wording to update:** `AccessRequest#same_network?` becomes same-project: a grant between two VMs of one project adds no rule and says the segment already allows it; one across projects on the same network is a normal OPNsense rule. The "Same network: not enforced" badge in `_access.html.erb`, `access-policies.md` and the `access.html` mockup change to match (mockup first).

## Acceptance criteria

- [ ] After the switch, a VM on private reaches only what its grants, egress grants and the baseline allow.
- [ ] The console plans and applies the network project after its own network is switched.
