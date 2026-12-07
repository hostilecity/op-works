# ACCESS-PROVIDER: the network project and the OPNsense integration

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.1, FR-6.4). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- **Choose the provider (OQ-8).** `browningluke/opnsense` has filter rules and aliases. Port forwards need destination NAT, which only the EthDevOps fork has. Record the choice in ADR 0016, and pin the version and lock file.
- **The network project.** `tf-config/projects/network/` gets a backend with its own state prefix, a provider block whose URL comes from the integration, and the `op-works:` naming convention. It starts with no rules. Infra CI validates it.
- **The integration.** OPNsense joins Settings, Integrations with three fields: URL, API key and API secret. They are sealed to the worker (CredentialBox, ADR 0003) and passed to the network project's runs only. The connection test reads the filter, alias and NAT endpoints and writes nothing. Optionally, a certificate pin, as fleet-cmdb has.
- **Runs.** The worker's catalog runs plan and apply for `network` like other projects. Nothing about the other projects changes.
- **Guard.** OPNsense's automation filter knows only rules created within it. The acceptance check makes a hand-made rule, applies, and confirms the rule is untouched.

## Acceptance criteria

- [ ] The OPNsense integration tests its key against the firewall filter, alias and NAT endpoints and is sealed to the worker; the network project plans and applies on the worker like any project.
- [ ] A hand-made rule in OPNsense is unchanged after an apply, and the provider and its version are pinned with the choice recorded in ADR 0016 (OQ-8).
