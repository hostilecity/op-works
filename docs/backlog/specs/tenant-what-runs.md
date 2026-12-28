# TENANT-WHAT-RUNS: Create tenant asks what will run there

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-S.6. Decisions: [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md), unchanged. The owner chose this item of the console's audit on 2026-12-28. The mockups are for his approval.

Today the page asks for a "posture", in firewall words, beside the network's details. One has to know the rules to pick.

## Drawn

| Page | What it shows |
|---|---|
| [`tenant-what-runs.html`](../../mockups/console/tenant-what-runs.html) | Apps and services, chosen at first as Protected is today |
| [`tenant-what-runs-public.html`](../../mockups/console/tenant-what-runs-public.html) | What faces the internet: what it can reach changes |
| [`tenant-what-runs-full.html`](../../mockups/console/tenant-what-runs-full.html) | No private networks left |

## What changes

- **The question is "What will run here?"** Each answer says what it is for and who can reach it, with its posture as a tag. The posture follows from the answer.

  | Answer | Posture | Who can reach it |
  |---|---|---|
  | Apps and services | Protected | Tenants you allow. The internet only through a Cloudflare Tunnel |
  | Databases | Private | Only protected tenants you allow |
  | Tunnels, runners and what faces the internet | Public | Tenants you allow, and the internet if you open a port |

- **What this creates** keeps three facts: its room, its network, and what it can reach. It says that the room and the network can't be changed later. The name's hint says the same of the name.
- **How it's made**, closed, has the rest: the range of addresses, what is always allowed, how many networks are left, and what it has today.
- **A posture with no networks left** can't be chosen, and says why, as today.
- "Needs approval" is level with the buttons, in the grey of a dialog's foot.

## What stays

- What is sent and saved: a name and a posture (`TenantRequest`). No migration, no new column.
- The rules of each posture (`AccessPosture`), and every check and refusal.
- The words Public, Protected and Private everywhere else.
- A name's own refusals show under its field when it is typed, reserved names included, so the hint no longer lists them.

## Tests

- Each answer sends its posture, and its words agree with `AccessPosture`: who it takes, and whether the web is built in.
- What can be reached and the network follow the answer, with and without script.
- A full posture can't be chosen. Pictures at 1400 and 390 px.

## Open, for the owner

1. **Are these the right three answers?** Pick: as drawn. An app behind a Cloudflare Tunnel belongs in Protected, so "websites" isn't the word for Public.
2. **Should the tenant's page show the answer later?** Pick: no, only its posture, as today. Nothing holds a tenant to its answer, so it could become untrue.
