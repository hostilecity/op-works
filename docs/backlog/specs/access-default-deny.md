# ACCESS-DEFAULT-DENY: default deny on protected and private, with a baseline

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.6, OQ-9). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- **Baseline.** Generated `tf-config/projects/network/baseline.tf`: DNS to OPNsense, each family's time source (Debian's pool for `systemd-timesyncd`; Ubuntu's NTS hosts on UDP 123 and TCP 4460, plus any bootstrap server, from UBI-SPIKE), the package mirrors, the fleet agent's API, and the console VM's route to OPNsense's API and GitHub. Shown read-only on each Access tab.
- **Switch-over, per network.** A change request whose plan lists every flow the grants and baseline allow on that network, then a block rule last on its interface. The owner removes OPNsense's hand-made pass rules for that network; the console never touches them.
- **Lock-out guard.** The plan refuses a switch that would cut the console VM from OPNsense's API, GitHub or the state bucket.
- **Same network.** Same-network traffic on protected and private is denied by default too (owner, 2026-12-08); op-works' access policies are the only way to allow a flow. ACCESS-DEFAULT-DENY decides and builds the enforcement. (OQ-9) Same-network traffic never crosses OPNsense, so it is enforced on each VM. The harden role already runs a default-deny nftables input chain (SSH plus what `/etc/nftables.d/*.nft` declares); the proposed mechanism narrows those service ports, and SSH, to the sources the grants name, and adds `DOCKER-USER` rules because Docker-published ports bypass the input chain. The choice is recorded in ADR 0016 before building; it touches the harden role and catalog roles of both families.
- **Leftovers to remove:** `AccessRequest#same_network?` and its confirmation, the "Same network: not enforced" badge in `_access.html.erb`, and the matching text in `access-policies.md` and the `access.html` mockup (mockup first).

## Acceptance criteria

- [ ] After the switch, a VM on private reaches only what its grants, egress grants and the baseline allow.
- [ ] The console plans and applies the network project after its own network is switched.
