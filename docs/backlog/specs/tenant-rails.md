# TENANT-RAILS: a tenant with public, protected and private rails

Implementation details for the GitHub issue with this key, and what its three following steps share. Requirements: FR-6.7, FR-6.3, FR-6.4, FR-6.5. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md), proposed. It says what the owner decided on 2026-12-28 and how each part works. This spec has the screens, the questions, the first step and what must be tried on the homelab. **Waiting for the owner's approval; nothing is built.**

Create tenant's question and its words come from TENANT-WHAT-RUNS (#660), which this supersedes: its three answers become checkboxes.

## Drawn

| Page | What it shows |
|---|---|
| [`rails-create.html`](../../mockups/console/rails-create.html) | Create tenant, all three chosen |
| [`rails-create-one.html`](../../mockups/console/rails-create-one.html) | One chosen, as the page opens |
| [`rails-create-none.html`](../../mockups/console/rails-create-none.html) | None chosen: the reason is in the button's place |
| [`rails-create-approve.html`](../../mockups/console/rails-create-approve.html) | Approving it |
| [`rails-half.html`](../../mockups/console/rails-half.html) | One rail isn't ready, the others work |
| [`rails-tenant.html`](../../mockups/console/rails-tenant.html) | The tenant's page: what flows, room per rail, instances by rail |
| [`rails-tenant-one.html`](../../mockups/console/rails-tenant-one.html) | One rail: the page as it is today |
| [`rails-settings.html`](../../mockups/console/rails-settings.html) | Settings: each rail with Drop, or why it can't be dropped |
| [`rails-add.html`](../../mockups/console/rails-add.html), [`rails-drop.html`](../../mockups/console/rails-drop.html) | Adding a rail, with what it opens, and dropping one |
| [`rails-request.html`](../../mockups/console/rails-request.html) | Request instance: which rail |
| [`rails-instance.html`](../../mockups/console/rails-instance.html), [`rails-move.html`](../../mockups/console/rails-move.html), [`rails-move-approve.html`](../../mockups/console/rails-move-approve.html) | An instance's rail, moving it, and approving that |
| [`rails-expose.html`](../../mockups/console/rails-expose.html), [`rails-expose-approve.html`](../../mockups/console/rails-expose-approve.html) | Exposing a port with a rail in front, and approving that |

**A tenant with one rail looks as it does today.** The word "rail" shows only where one can be added, and once there are two.

## Open, for the owner

1. **Does exposing a port need approval when it opens something?** Pick: yes. It opens the firewall to a whole rail, and everything else that does so is approved.
2. **When a tenant with several rails is allowed into another tenant, is it the whole tenant or one rail?** Pick: one rail. Allowing the app shouldn't also let the tunnel in.
3. **A new rail in front of ports that are exposed already: do they open to it at once?** Pick: yes, each listed in the approval. "Exposed" then means the same everywhere.
4. **Are the three answers on Create tenant right?** Pick: as drawn, from #660. An app behind a Cloudflare Tunnel belongs in Protected, so "websites" isn't the word for Public.

## Step 1: TENANT-RAILS, today's tenants have one rail

Nothing changes on the network or on screen.

- **Database.** `tenant_rails`, one row for each new tenant, from its columns. The old columns stay, and are written too, until a later release no longer reads them, as two versions run side by side during a deploy.
- **Code.** What reads a tenant's posture, /28, VLAN or interface reads its rail's: placement, access rules, the tenants file, moves, summaries and the checks of plans.
- **Terraform.** `tenant` and `alias` as optional fields, and an empty `openings`. The wider name patterns.
- **Reserved names** for new tenants.

**Done when:**
- The network and host projects and every tenant's root plan no changes, shown from the real plans and by a test over a copy of today's file.
- The tenants file and every tenant's access file are written byte for byte as they are on main.
- A change opened before the deploy is approved and applied after it.

## The other steps

2. [RAILS-CREATE](rails-create.md): make a tenant with several rails, and open exposed ports between them.
3. [RAILS-ADD-DROP](rails-add-drop.md): add a rail, or drop an empty one.
4. [RAILS-MOVE](rails-move.md): move an instance between rails.

Then `ONLINE-ONE-CHANGE` (#666) is built on this. Its spec says that a new tunnel goes on the app's own instance and that the same tenant needs no rule. Both need another look first: the tunnel's place is the public rail, and the way to the app is an exposed port.

## On the homelab

What only the real network can prove, in this order, with a tenant made for it:

1. **Step 1's plans are empty** for `network`, `host` and all eight tenants, before it is applied.
2. **A long name.** OPNsense takes `t_<name>_protected` as an interface's description and ESXi as a port group's name, for a tenant's name of 24 characters.
3. **Three interfaces in one go.** Each assignment reconfigures OPNsense. Watch that the Wi-Fi, the cameras and the other tenants stay up.
4. **The switch carries the VLAN** of each new protected rail. Public's and Private's are direct cables.
5. **What is open.** From an instance on each rail, try an exposed and an unexposed port on each other rail, and the way back. Public to Private must fail.
6. **What reaches outside.** Only Public opens a website. DNS and time work on all three.
7. **A move,** each way. How long the instance is off, how long OPNsense keeps the old address, and that the old address isn't given out again meanwhile.
8. **A drop and an add** of the same posture. OPNsense may give the new interface an identifier that another had.

## Ours, for review

The names of new rails' port groups and aliases, and the reserved names. One approval for all rails. A tenant that goes on when one rail isn't ready. Protected chosen at first.
