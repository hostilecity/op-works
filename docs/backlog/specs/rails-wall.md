# RAILS-WALL: public never reaches private, whatever else allows it

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md) section 4. Built; it is applied by hand, [below](#applying-it).

Time, the baseline and an outbound rule to an alias all come before the block of private ranges, so a public tenant can reach a private address today. This closes that before a tenant can have both rails.

## What it adds

**In `modules/tenant`**, for the tenants that exist and every later rail, in this order after DNS (4100):

| Sequence | Rule | On |
|---|---|---|
| 4105 | Block the private networks, every port and protocol | Public |
| 4108 | Time (UDP 123, TCP 4460) to the tenant's own gateway | All |
| 4110 | Time to anywhere but the tenants' networks: today's two rules, whose destination changes | All |

**In the network project**, two aliases of the console's own:

| Alias | Holds | Used by |
|---|---|---|
| `opw_private_networks` | The private pool and the old private /24 | The block |
| `opw_tenant_networks` | All three pools and the old private /24 | The time rules, inverted |

- **One alias for all pools.** An OPNsense rule takes one destination. Three inverted rules, one for each pool, would each let the other two through.
- **The gateway's rule is made first** (`depends_on`), since the gateway is in the pool that the other rule then leaves out. No instance is without time in between.
- **If an alias were ever empty**, the block would match nothing and the time rule everything, which is today's behaviour. Nothing else depends on them.
- The pools are written in `tenants.tf`, as Terraform can't read `config/console.yml`. A spec holds the two equal.

## The old networks

| Old network | Here | Why |
|---|---|---|
| Private, `10.29.0.0/24` | In both aliases | It is private, and no public tenant or time rule should lead there |
| Public, `10.28.0.0/24`, and protected, `10.27.0.0/24` | In neither | A tenant that takes time from a machine there keeps it |

**Nothing changes for what is on them.** Their instances follow the owner's own rules, on interfaces that the console has none of these rules on. So this doesn't stop the old public network from reaching a private rail, if a rule of the owner's allows that. A block there would come before his rules and could cut something he opened. The homelab list in [TENANT-RAILS](tenant-rails.md#on-the-homelab) tries it before the first private rail is used.

## Before it: does a public tenant use something private today?

From then on that stops, even where an outbound rule allows it. Two places say so:

1. **Which aliases.** On main, `alias =` in `tf-config/projects/network/access_tenant_<name>.tf` for each tenant that `tf-config/generated/tenants.tfvars` calls `public`. In the console: the tenant, **Access**, Outbound.
2. **What each holds.** In OPNsense, **Firewall → Diagnostics → Aliases**: choose the alias, and look for an address that starts with `10.29.`. It shows names as the addresses they have now, which Firewall → Aliases doesn't.

`tenant_baseline`, in `networks.auto.tfvars`, is the third place an address could be. It is empty today.

## Applying it

**By hand, from the owner's Mac,** as the last change of every tenant's rules was (#369). It also changes the console's own tenant, so it shouldn't depend on the console to be undone.

So there is **no approval page for it**. The plan is what he approves:

```sh
git switch main && git pull
tf-config/bin/tf network init -input=false
tf-config/bin/tf network plan -out=/tmp/wall.tfplan
```

**It must say** `2 + 2 × tenants + public tenants` to add, `2 × tenants` to change and **0 to destroy**. With the nine tenants of 2026-12-28, seven of them public, that is **27 to add, 18 to change, 0 to destroy**. A tenant with no interface yet doesn't count.

- **Added:** `opw_private_networks`, `opw_tenant_networks`, each tenant's `time ntp from its gateway` and `time nts from its gateway`, and each public one's `block private networks`.
- **Changed:** each tenant's `time ntp` and `time nts`, whose `destination` goes from `net = "any"` to `net = "opw_tenant_networks"` and `invert = true`. Nothing else of them.

Anything else in it was there before: stop, and look at that first. Then:

```sh
tf-config/bin/tf network apply /tmp/wall.tfplan; rm /tmp/wall.tfplan
```

**If the apply stops partway,** what it did stays, and every step of it is safe to stop at: the gateway's time rules come before the others are narrowed. The saved plan can't be used again. Make a new one with the same two commands, `plan` and `apply`. It has **fewer than 27 to add and 18 to change, and still 0 to destroy**. Once nothing is left it says "No changes".

**Between the merge and this,** a change of access rules is refused and says that the network rules have to be put back as main has them first. A new tenant is refused too. So apply it right after the merge, with no such change under way.

**Changes that wait for approval** ask once more after this merge, as after any that touches `tf-config/modules/`: what their plan was made from has changed.

### What the console's pages say

- **A tenant made later** lists the new rules among its Starting rules: "Block tenant shop (…) → the private networks (…), Everything", and "tenant shop (…) → anywhere but the tenants' networks (…), UDP 123".
- **A tenant's second change, if one was waiting,** would list every other tenant's rules under what is from outside the request, by address. Don't approve it: apply this first.

## Seeing that it works

On one instance of each posture, once before and once after:

```sh
ssh <user>@<instance> 'getent hosts deb.debian.org; curl -s -o /dev/null -w "web %{http_code}\n" http://deb.debian.org; sudo systemctl restart systemd-timesyncd; sleep 15; timedatectl timesync-status | grep -E "Server|Packet count"'
```

- **DNS** prints an address, and **web** a number other than `000`. On a protected or private instance web works only where an outbound rule allows it, so compare it with what it was before.
- **Time** names a server, with a packet count of 1 or more. On Ubuntu: `sudo systemctl restart chrony; sleep 15; chronyc -n sources`, with a line that starts with `^*`.

**A connection that is open already isn't cut.** OPNsense lets one that was allowed go on until it ends, so one from a public tenant to a private address lasts until then. To end it at once: Firewall → Diagnostics → States, find it by the private address, and delete it.

**That the wall stands:** ask OPNsense itself for the time at its address on the old private network, from an instance of a public tenant:

```sh
ssh <user>@<public instance> "python3 -c 'import socket; s = socket.socket(2, 2); s.settimeout(5); s.sendto(b\"\\x23\" + bytes(47), (\"10.29.0.1\", 123)); print(len(s.recv(48)), \"bytes: open\")'"
```

Before, it prints `48 bytes: open`. After, it ends with `timed out`. If it times out before too, that address doesn't answer: use one on the private network that does.

No tenant is private today, so that posture is only proven by `terraform test` until the first private rail.

## The way back

**All of it,** from the Mac, with main as it was before the merge:

```sh
git switch --detach <the commit before the merge>
tf-config/bin/tf network plan -out=/tmp/back.tfplan    # 18 to change, 27 to destroy, 0 to add
tf-config/bin/tf network apply /tmp/back.tfplan; rm /tmp/back.tfplan; git switch main
```

Then revert the pull request, so main says the same. The time rules are widened before the aliases go (`create_before_destroy`). If OPNsense still says that an alias is in use, run plan and apply once more.

**One tenant, at once:** in OPNsense, Firewall → Automation → Filter, turn off `opw t_<name> block private networks`, and Apply. The next plan turns it on again.

## Done when

- The network project's plan adds the two aliases, the block and the gateway's time rules, changes the time rules' destination, and does nothing else.
- On the homelab a public tenant can't reach a private address on any port, an alias that holds one included.
- Every tenant's instances still keep time, Debian's and Ubuntu's.
