# TENANT-RAILS: a tenant with public, protected and private rails

Implementation details for the GitHub issue with this key, and what its three following steps share. Requirements: FR-6.7, FR-6.3, FR-6.4, FR-6.5. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md). It says what the owner decided on 2026-12-28 and how each part works. This spec has the screens, the questions, the first step and what must be tried on the homelab. Approved by the owner on 2026-12-28; step 1, RAILS-CREATE, RAILS-ADD-DROP and RAILS-MOVE are built; each step's spec says how.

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

## Decided by the owner, 2026-12-28

He approved the drawings with these answers. That only exposed ports are open between rails, and in one direction only, he decided before.

1. **Exposing a port needs approval when it opens something.** It opens the firewall to a whole rail, and everything else that does so is approved.
2. **A tenant with several rails is allowed into another tenant by one rail.** Allowing the app doesn't also let the tunnel in.
3. **A new rail in front of ports that are exposed already reaches them,** each listed in the approval. "Exposed" means the same everywhere.
4. **The three answers on Create tenant** are as drawn. An app behind a Cloudflare Tunnel belongs in Protected.

## Step 1: TENANT-RAILS, today's tenants have one rail

Nothing changes on the network or on screen.

- **Database.** `tenant_rails`, one row for each new tenant, from its columns. The old columns stay and are what counts until a later release. A row that the old version writes during the deploy, or that the migration missed, is filled in from them.
- **Code.** What reads a tenant's posture, /28, VLAN or interface reads its rail's: placement, access rules, the tenants file, moves, summaries and the checks of plans.
- **`Runs::MainMoved`** knows both kinds of key, and an entry it can't read counts as changed.
- **Terraform.** `tenant` and `alias` as optional fields of an entry; `rail` as an optional field of an instance and of an outbound rule in `modules/tenant_access`, with the limits by the target's rail; the wider name patterns.
- **Reserved names** for new tenants. A tenant made in this step still has the bare key.
- **The proof:** one command that plans every root before and after, and says that nothing changes ([below](#proving-that-nothing-changes)).

**Done when:**
- The network and host projects and every tenant's root plan no changes, shown from the real plans and by a test over a copy of today's file.
- The tenants file and every tenant's access file are written byte for byte as they are on main.
- A change opened before the deploy is applied after it, asked for once more where any such merge asks.
- A tenant with no entry under its bare name plans, shown by `terraform test`.

### Built, and what differs

- **A tenant's rail is made from its own columns when it is asked for** (`Tenant#rail`), and nothing reads the rows of `tenant_rails` yet but a rule's check, for a rail with a long key. A row follows its tenant when that is saved. What the version before wrote during a deploy is filled in by the worker every minute.
- **What is a rail's now:** the names and addresses, the tenants file, the rules between tenants, the checks of plans and the summaries. What reads a tenant's posture or interface alone still reads its columns, which are the same thing until RAILS-CREATE.
- **What still takes a tenant's name for a rule's source** is RAILS-CREATE's: the Access tab, the check before a tenant is deleted, moves, and what a service reaches.

### Proving that nothing changes

[`console/script/same_plans.rb`](../../../console/script/same_plans.rb) plans `network`, `host` and every tenant's root at two commits and compares the plans as an approval does. It runs in the worker, which has the credentials, and needs nothing of the change it checks. So it can run before the merge. From the repository:

```sh
C=<user>@<the console>
P=<the pull request's number>
git fetch origin main pull/$P/head:pr-$P
B=$(git rev-parse pr-$P)
A=$(git merge-base origin/main $B)
W='$(docker ps -qf label=service=console -f label=role=worker | head -1)'
git show ${B}:console/script/same_plans.rb | ssh $C "docker exec -i $W bin/rails runner - $A $B"
```

`A` is the commit before and `B` the one after, by their whole ids, so what was compared is what is merged. The script itself comes from `B`; for a pull request without it, take it from a commit that has it.

It only plans: no state is written, nothing is locked and nothing is recorded in the console. It ends with `Nothing changes: 12 roots plan the same at both.` (`network`, `host`, the old `platform` root and nine tenants, on 2026-12-28) or says which root doesn't, with the addresses and never a value. A difference that is in both, because main isn't applied there or something was changed by hand, is named and doesn't count. Something changed by hand between the two plans of a root shows as a change: run it again.

**It doesn't start** while a run or a deploy is going on, or in the 25 minutes before the hourly plans (at :07) and the other large scheduled runs, since it shares the worker's memory. It says when to try again. A run that starts later isn't held up, so start none meanwhile. A folder that no root can be called by stops it too.

It gives the pull request's Terraform the credentials to read with, as planning any pull request does. Run it on one that has been reviewed.

**Before and after the merge** are the same command with other commits: `A` and `B` as above before it, and after it main's commit before the merge and the merge itself.

## The other steps

2. [RAILS-WALL](rails-wall.md): public rails can't reach the private networks, whatever else allows it.
3. [RAILS-CREATE](rails-create.md): make a tenant with several rails, and open exposed ports between them.
4. [RAILS-ADD-DROP](rails-add-drop.md): add a rail, or drop an empty one.
5. [DNS-TTL](dns-ttl.md): an instance's DNS record lives 5 minutes.
6. [RAILS-MOVE](rails-move.md): move an instance between rails.

Then `ONLINE-ONE-CHANGE` (#666) is built on this. Its spec says that a new tunnel goes on the app's own instance and that the same tenant needs no rule. Both need another look first: the tunnel's place is the public rail, and the way to the app is an exposed port.

## On the homelab

What only the real network can prove, in this order, with a tenant made for it:

1. **Step 1's plans are empty** for `network`, `host` and every tenant, before it is applied.
2. **A long name.** OPNsense takes `t_<name>_protected` as an interface's description and ESXi as a port group's name, for a tenant's name of 24 characters.
3. **Three interfaces in one go.** Each assignment reconfigures OPNsense. Watch that the Wi-Fi, the cameras and the other tenants stay up.
4. **The switch carries the VLAN** of each new protected rail. Public's and Private's are direct cables.
5. **What is open.** From an instance on each rail, try an exposed and an unexposed port on each other rail, and the way back. Public to Private must fail, on UDP 123 and TCP 4460 too, and **so must each legacy network to a private rail**. After a port is closed, see whether a connection that was open goes on.
6. **What reaches outside.** Only Public opens a website. DNS and time work on all three.
7. **A move,** each way. How long the instance is off, how long OPNsense keeps the old address with the record's 5 minutes, and that nothing new gets it for 10.
8. **A drop and an add** of the same posture. OPNsense may give the new interface an identifier that another had.

## Ours, for review

The names of new rails' port groups and aliases, and the reserved names. One approval for all rails. A tenant that goes on when one rail isn't ready. Protected chosen at first.
