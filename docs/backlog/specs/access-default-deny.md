# ACCESS-DEFAULT-DENY: default deny on protected and private, with a baseline

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.6, OQ-9). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- **Baseline.** Generated `tf-config/projects/network/baseline.tf`: DNS and NTP to OPNsense, the package mirrors, the fleet agent's API, and the console VM's route to OPNsense's API and GitHub. Shown read-only on each Access tab.
- **Switch-over, per network.** A change request whose plan lists every flow the grants and baseline allow on that network, then a block rule last on its interface. The owner removes OPNsense's hand-made pass rules for that network; the console never touches them.
- **Lock-out guard.** The plan refuses a switch that would cut the console VM from OPNsense's API, GitHub or the state bucket.
- **Same network.** Denied by default too (OQ-9, answered 2026-12-08): the owner configures the default deny, and grants are the only allow. This issue records how it is enforced (a host firewall each VM builds from its grants, or separate segments), generates the same-network allows from grants, and checks that an ungranted flow between two VMs on one network fails.

## Acceptance criteria

- [ ] After the switch, a VM on private reaches only what its grants, egress grants and the baseline allow.
- [ ] The console plans and applies the network project after its own network is switched.
