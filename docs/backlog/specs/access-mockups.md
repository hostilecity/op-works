# ACCESS-MOCKUPS: exposures and access grants on the instance page, and the network on it

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.2, FR-6.3). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- `instance.html`:
  - a Network row, which also covers NETWORK-SHOW;
  - an **Exposes** card: name, ports, protocol, and who may reach each one;
  - **Expose** and **Request access** forms. The source is an instance, a network (public, protected or private) or the internet.
- `run.html`, or the change page: an access change's plan, with the rules and aliases added or removed, named with the `op-works:` prefix.
- Desktop (1400 px) and phone (390 px) screenshots on `pr-screenshots`.

## Acceptance criteria

- [ ] The instance page mockup shows its network, what it exposes, who may reach each exposure, and an Expose and a Request access form, at desktop and phone widths.
- [ ] The change page mockup shows an access change's plan: the OPNsense rules and aliases it adds or removes.
