# ACCESS-PROVIDER: the network project and the OPNsense integration

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.1, FR-6.4). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- **Choose the provider (OQ-8).** `browningluke/opnsense` has filter rules and aliases. Port forwards use OPNsense's destination NAT API, which needs OPNsense 26.1 or later (the homelab runs 26.7.7, OQ-8); ADR 0016 pins `browningluke/opnsense` 0.26.0, which has them. Record the choice in ADR 0016, and pin the version and lock file.
- **The network project.** `tf-config/projects/network/` gets a backend with its own state prefix, a provider block whose URL comes from the integration, and the console's naming convention (as built: aliases `opw_…`, rule descriptions `opw …`; ADR 0016's note on naming replaces the `op-works:` prefix first planned). It starts with no rules. Infra CI validates it.
- **The integration.** OPNsense joins Settings, Integrations with three fields: URL, API key and API secret. They are sealed to the worker (CredentialBox, ADR 0003) and passed to the network project's runs only. The connection test reads the filter, alias and NAT endpoints and writes nothing. Optionally, a certificate pin, as fleet-cmdb has.
- **Runs.** The worker's catalog runs plan and apply for `network` like other projects. Nothing about the other projects changes.
- **Guard.** OPNsense's automation filter knows only rules created within it. The acceptance check makes a hand-made rule, applies, and confirms the rule is untouched.

## Status

- **Part 1 (this pull request):**
  - the `network` project, with its backend, the provider pinned to 0.26.0, and credential-bound variables;
  - the OPNsense integration, with an address, an optional certificate pin, and the API key and secret in a box each (sealed together as `key:secret`), and a connection test that reads filter, alias and NAT, and is refused the system and firmware APIs;
  - the worker refusing committed `opnsense_*` values.
- **Part 2 (#129):** the worker can plan `network`, with OPNsense's credentials instead of vSphere's and Cloudflare's. Propose and apply runs for it, and anything in the console that starts them, come with ACCESS-POLICIES' change requests (R129-3). This part adds:
  - a `terraform_project` run parameter (`Projects.terraform`);
  - the database's provider check now allows `opnsense`;
  - a plan of `network` records no instances.

  From review R128:
  - Only VM projects get the vSphere `-var` flags, since an undeclared `-var` is an error (R128-8).
  - Mask the key and the secret apart, with `Checks::Opnsense.secrets` (R128-6).
  - Trust OPNsense through `SSL_CERT_FILE` with the pinned certificate, as for vSphere. Go also checks the name, so check the pinned certificate's names against the address's host first, and say so when they differ (R128-7).

## Acceptance criteria

- [ ] The OPNsense integration tests its key against the firewall filter, alias and NAT endpoints and is sealed to the worker; the network project plans and applies on the worker like any project.
- [ ] A hand-made rule in OPNsense is unchanged after an apply, and the provider and its version are pinned with the choice recorded in ADR 0016 (OQ-8).
