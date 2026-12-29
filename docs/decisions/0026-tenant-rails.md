# ADR 0026: A tenant has one to three rails, each its own VLAN, /28 and posture

- Status: Accepted. The owner approved it with its mockups on 2026-12-28 (pull request #668), after the design review whose points are written in here. What he decided himself is under "Decided by the owner". TENANT-RAILS (every tenant has the one rail it had), RAILS-CREATE (a tenant with several, and what is open between them), RAILS-ADD-DROP (one added or dropped) and RAILS-MOVE (an instance moved between them) are built.
- Decision issue: DEC-26 (TENANT-RAILS)
- Requirements: `FR-6.7`, `FR-6.3`, `FR-6.4`, `FR-6.5`, `FR-6.6`, `NFR-1`
- Amends:
  - [ADR 0021](0021-tenants-one-vlan-each.md) section 1 (one VLAN, one /28 and one posture per tenant), section 3 ("within one tenant a grant adds no rule") and its rejection of "one VLAN per project on each network";
  - [ADR 0023](0023-tenants-own-roots-cross-state-moves.md) point 3 (what creating a tenant asks for and makes);
  - [ADR 0024](0024-tenant-postures-explicit-egress.md) sections 1 and 2 (every flow into a protected or private network is a grant).

## Context

A tenant today is one VLAN with one /28 and one posture. An app with a tunnel, a web server and a database is either all in one tenant, where each instance reaches every port of the others, or in three tenants with rules written by hand between them.

The owner asked for one tenant that holds all three, with the tunnel or runner in public, the apps in protected and the database in private.

## Decided by the owner, 2026-12-28

1. A tenant can have several rails: public, protected and private, chosen when it is made, at least one.
2. They reach each other by themselves in one direction: Public → Protected → Private. Public never reaches Private.
3. Between rails, only the ports an instance exposes are open, with no rule to write. Replies work.
4. Rails can be added and dropped later. One is dropped only when it is empty.
5. An instance can be moved between its tenant's rails.
6. Every rail is a /28.
7. Today's tenants keep the one rail they have, and their instances are on it.
8. Exposing a port needs approval when it opens something.
9. When a tenant with several rails is allowed into another tenant, it is one of its rails that is allowed, not the whole tenant.
10. A new rail reaches the ports behind it that are exposed already, each listed in its approval.
11. Create tenant asks what will run there, with the three answers as drawn.

## Decision

### 1. The model

A **rail** is what a tenant's network is today: a posture, a VLAN, a /28, an ESXi port group, an OPNsense interface, a Kea subnet and an alias. A tenant has one to three, **at most one of each posture**. The VLAN and the /28 come from the posture's pools, as now (ADR 0021 section 2), so the limit of 99 is per posture and counts rails.

The tenant keeps what isn't network: its name, page, Terraform root, state and rules file. One root for all its rails means a move between them never crosses states.

In the console, a `tenant_rails` row holds the posture, key, VLAN, /28, device, interface, state and changes that are `tenants` columns today. An instance's rail is read from its root's plan, as its network is today.

Inside one rail nothing changes: its instances reach each other on every port, and OPNsense never sees it.

### 2. State addresses: nothing is made again

`module.tenant[...]`, `vsphere_host_port_group.tenant[...]` and `var.tenants` are keyed by the tenant's name. That key becomes **the rail's key**:

- **A rail that exists today keeps its tenant's name as its key**, for good: `payments`. Its addresses, port group (`t_payments`) and alias (`opw_t_payments`) don't change.
- **Every rail made after this** has the key `payments/public`, the port group and interface `t_payments_public`, and an alias made by `AccessFile.alias_name`, which fits OPNsense's 31 characters.

**When the new form starts.** Step 1 still makes a tenant as today, with the bare key. From step 2 (RAILS-CREATE) every new rail has the long key, a new tenant's only rail too. So a tenant may have no entry under its bare name: one made after step 2, or one whose first rail was dropped.

There are **no `moved` blocks**, and step 1's plans are empty. A key is never changed, not even when the rail that holds the bare name is dropped.

`t_payments_public` is also what a tenant called `payments-public` would get. So names ending in `-public`, `-protected` or `-private` become reserved for new tenants. None of today's tenants has one.

### 3. The tenants file

`tf-config/generated/tenants.tfvars` stays a map called `tenants`. A new rail's entry has two more fields, `tenant` and `alias`:

```hcl
"payments/public" = {
  tenant    = "payments"
  name      = "t_payments_public"
  alias     = "opw_payments_public_1a2b3c"
  posture   = "public"
  ...
}
```

Both are `optional` in the roots' variable types. An entry without them is read as today: its key is its tenant, and its alias is `opw_<name>`. So **the old form is valid as it is**, today's file isn't rewritten, and there is no second format to retire. A change opened before the code changes still writes a file that the new code reads.

**What knows only today's keys and names** has to take the new ones before the first is written, in step 1:

- the name patterns in `modules/tenant` and the host root, and `Integrations::Opnsense::NAME`;
- `Runs::MainMoved`: `ENTRY` finds an entry by its key, and "its own entries" are the tenant's bare key and every `<tenant>/<posture>`. An entry it can't read counts as a change, never as none. This matters most: missed, an approval would stand although the tenant's own network had changed;
- `Runs::ReachWork`, `Runs::ChangeSummary` with its tenant and instance rules, the check of a tenant's removal, and `Generated::TenantAccessFile`, which work out an alias or an interface from the tenant's name.

A tenant's root names its rails one by one, never with a loop over `var.tenants`, because `MainMoved` relies on a root reading only its own entries.

**The rules file carries rails.** `modules/tenant_access` takes the posture and the outbound interface from `var.tenants[var.tenant]`, which a tenant without a bare key doesn't have. So each instance and each outbound rule in the file gets an optional `rail`, a key of `var.tenants`, and without it the tenant's name is used. A rule's source is a rail's key already. **The posture's limits go by the rail of the target**, one target at a time. The module takes this in step 1, and the console writes `rail` only for a rail whose key isn't the bare name, so today's files stay as they are.

### 4. The rules between rails

**They are generated from the exposed ports**, into the tenant's own `access_tenant_<name>.tf`, as a new list, `openings`: an id, the rail it comes from, the instance and the port. `modules/tenant_access` makes each a pass rule, like a grant's:

- on the interface of the rail in front, from that rail's alias;
- to the instance's host alias and the port's alias.

| From | To | |
|---|---|---|
| Public | Protected | Exposed ports |
| Protected | Private | Exposed ports |
| Public | Private | Never |
| Private or Protected | the rail in front of it | Never |

With no protected rail, Public and Private have nothing between them.

**The order in OPNsense.** The openings are at 5000, where grants are: after DNS, time and the baseline (4100s), and before Public's block of private ranges (8900), its web rule (8910) and the last block (9000).

**Those blocks aren't enough today.** What comes before them can reach a private address: time (4110, to anywhere), the baseline (4120) and an outbound rule to an alias of the owner's (5000). So, in a change of its own between steps 1 and 2 (RAILS-WALL), which adds rules to today's tenants:

- **Every public rail gets a block of the private pool** (`10.29.192.0/20`) and the old private /24, right after DNS and before time. Nothing may open it: a private rail takes no public one.
- **Time goes to the gateway, and to anywhere that isn't a tenant's network.** The rule's destination becomes one alias of the three pools and the old private /24, inverted, with a rule for the gateway before it. One alias, because three inverted rules would each let the other pools through. Otherwise UDP 123 and TCP 4460 would be open between all rails, exposed or not. A grant or an opening on those ports still works, as it comes later.

What the owner puts in the baseline or in an alias can still lead from Protected to Private. That is his to write, and it is said beside those settings.

**The posture limits are enforced where ADR 0024 has them:** the console, the generated file's check, and the module, whose plan fails for an opening in any other direction or between two tenants.

**A tenant with one rail has no openings.** The list isn't written, so its file stays as it is byte for byte.

### 5. Exposing a port becomes a change, where it opens something

Today exposing is saved at once with no approval, because it opens nothing (ADR 0001's exception). With a rail in front it opens the port to every instance on that rail, so it is a change of the network project: planned, approved and applied. The approval names the port, the instance and who can reach it. The plan may make only what the approval lists, compared as SERVICE-REACH does. Taking an exposed port away is a change too, and closes it.

It stays as today on a rail with none in front: Public always, and any tenant with one rail.

**A port shows as exposed only once its change is applied.** While that waits it shows as pending, and after a reject it isn't there. The row is made by the apply, not by the form.

**Closing a rule doesn't end what is connected.** OPNsense keeps an open connection until it ends. So after a change that closes something, the worker clears the states between the two sides. The key needs one more privilege for that (Diagnostics: Show States), which is looked for before the approval is shown. Without it, the approval says that open connections last until they end. If clearing fails after the apply, the change says that they may still be open.

### 6. Other tenants, and what a rail reaches

- **Rules between tenants stay ADR 0024's.** What a rail takes follows the rail's posture, not the tenant's.
- **The source is a rail**, since a rule sits on one interface and matches one alias. A tenant with one rail reads as today. One with several is picked by rail: "platform, public".
- **Outbound rules belong to a rail**, for the same reason. The Access tab asks which rail only when there are several.
- **What a service must reach** is compared with, and allowed for, the rail of its instance.
- **SSH from the management networks, DNS, time and the baseline** are per rail. `modules/tenant` makes them for each entry already.
- **A runner on a public rail deploys to an app over SSH only when the app exposes port 22.** That opens 22 to everything on the public rail, and a key is still needed. `tenant_management` stays as it is: it opens SSH into every tenant.
- **Kea** has a subnet per rail, and each interface joins Kea's list as now.

### 7. Making a tenant with several rails

The two changes of ADR 0021 section 5 cover all its rails. There is no approval per rail.

1. **Change 1:** each rail's port group and VLAN device, and the tenant's root.
2. **The worker assigns each interface** in turn, one at a time as now.
3. **Change 2:** the DHCP, alias and rules of every rail that was assigned.

**When one can't be assigned,** change 2 goes on with the others, and the tenant is usable on them. The page names the rail that isn't ready and shows the hand step it has today. Once finished, that rail has a change 2 of its own, which lists what it opens like any added rail.

**Ready is said of a rail.** A tenant is ready when one of its rails is. A rail that is stuck, being added or being dropped doesn't make the tenant not ready: its other rails take instances, and other tenants can be made.

### 8. Adding and dropping a rail

**Adding** is the same two changes for one rail. Change 1 also writes the root's `providers.tf` with the new port group, and that root must plan no changes. Change 2 has the openings that the new rail brings: a public rail in front of `web-1` opens its exposed ports, and the approval lists them.

**Dropping** is ADR 0021's deletion for one rail: its rules, then its interface, then its VLAN device and port group. It is refused, with the reason in the button's place, while:

- an instance is on it or on its way to it;
- another tenant's rule comes from it;
- it is the tenant's last rail.

**The rail is marked as being dropped when the drop is proposed,** under the request lock. From then on no instance is requested onto it or moved to it, and no rule is made from it. All of the above is checked again just before the merge. A rejected drop takes the mark away.

Its own outbound rules go with it, and the approval lists them.

**Deleting the tenant** does the same for all its rails in one go.

### 9. Moving an instance between rails

It is one in-place change of the instance's network card, in the tenant's own root:

1. **The network project:** what no longer holds is taken away. Nothing is opened.
2. **The tenant's root:** the card, and nothing else.
3. **A restart,** and the wait for an address in the new /28.
4. **Its DNS record,** in a second apply.
5. **The network project again:** what the new rail opens, once OPNsense has the new address.

**New openings come last.** OPNsense knows the instance by its DNS name. Opened first, a rule for a move from Private to Public would let Public in at the old, private address.

Steps 1 and 5 are two plans of one approval: the approval lists both, and step 5 may make only what it lists.

This is lighter than TENANT-MOVE. There is no import, no `removed` block, no second state, no tidy change, no records to move and nothing to abandon. It is close to ADR 0021 section 4's in-place move, which was built and then removed. Its disks, volumes, services, backups, name and MAC address stay.

**It still holds the network project and the tenant's root while it runs,** as a move does, so that nothing is planned halfway. Each finished step is recorded, and Try again goes on from there.

**What the approval says:** the new rail, the new address and the restart, what closes, what stays open and what opens. Being beside other instances opens every port between them, so that is said too.

**Refused** when the new rail is full, not ready or being dropped; when a rule to the instance isn't one the new posture takes; and for the console's own instance. **A port open to the internet is one of those rules:** it comes in on WAN, so no rail's rules would stop it. The move waits until it is removed.

**What else names the old address** is what `MoveRequest::HOLDERS` lists today.

**The old address lingers.** OPNsense follows the instance's DNS name, whose record lived an hour (`ttl = 3600`) until DNS-TTL.

- **The record's life is 5 minutes,** by a change of its own before RAILS-MOVE (DNS-TTL).
- **For 10 minutes after a move, nothing new is put on the rail it left,** so its old address isn't given to another instance while a rule may still point there. One time on the rail says until when.
- **The approval says that connections to the instance may fail for some minutes.**

### 10. Legacy tenants and the console's own

- **Legacy tenants have no rails.** They are never converted (ADR 0023 point 2).
- **The console's tenant is converted like the others,** with an empty plan. It can have more rails. The console's own instance isn't moved between them by the console, and `tenant_management` names its network by hand.
- **A move from another tenant** picks a rail when the target has several.

### 11. NFR-1

- **No new credential or privilege,** unless clearing open connections turns out to need one. That would be asked for then. The OPNsense key, `op-works-net` and the instance account do what they do today.
- **Less is walled off than with three tenants.** Exposing a port opens it to a whole rail, without anyone naming who may use it.
- **The rails of a tenant share a Terraform root and state.** A wrong plan there can touch all of them, as with one network today.

### 12. The deploys

- **Two versions run side by side for a while.** The old one may write a tenant's row after the migration has copied it. So the new one reads the old columns as what counts until a later release, and the worker fills the rails in again from them every minute.
- **A change approved before a merge that touches `modules/` or the tenants file's readers asks for approval once more,** as any such merge does today.

## Rejected

- **Everything open between rails.** A public instance that is taken over would reach every port of the apps.
- **A `rails` list inside each tenant's entry.** The module addresses would change, and today's tenants would need `moved` blocks for every object they have.
- **Each new rail in a tenant of its own, joined on screen.** Three roots and states for one app, and a move between rails would cross states.
- **One rule per pair of rails, with an alias of all exposed ports.** It would open each port on every instance, not only on the one that exposes it.

## Consequences

- An app, its database and its tunnel can be one tenant, with the database out of the tunnel's reach.
- Exposing a port can need approval, where today it never does.
- The three networks of a full tenant take one of 99 in each posture.
- A port exposed for one purpose is open to the whole rail in front.
- A public tenant loses one thing it could do: reach a private network through an alias or the baseline.
