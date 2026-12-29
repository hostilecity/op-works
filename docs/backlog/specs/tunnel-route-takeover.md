# TUNNEL-ROUTE-TAKEOVER: a route takes over a DNS record that points to another tunnel

Implementation details for the backlog entry with this key. Requirement: FR-6.8. It changes one rule of [CLOUDFLARE-TUNNEL-SERVICE](cloudflare-tunnel-service.md): "an existing record is refused". The amendments to ADR 0003 and ADR 0004 await the owner.

## Why

Hostnames move from a tunnel made by hand to one of the console's (`docs/runbooks/break-out-lb.md`, pull request #510). Deleting the record first takes the site down until the change is applied. For the console's own hostname it also takes away the page where the change is approved.

## What may be taken over

The hostname's only record, a proxied CNAME to `<id>.cfargotunnel.com`, that nothing here manages:

- its target isn't the tunnel of an instance the console knows;
- no Terraform file on main names the hostname.

Every other record refuses the change, as before.

## Steps

1. **Add route** says "Points to another tunnel today. This change moves it here.", from the Cloudflare integration's last test. It is a hint only.
2. **The propose run** asks Cloudflare. It keeps the record's ID and target on the change, and writes the import. The change's page says "Points to another tunnel" and "Points to this tunnel", and where to point it to send it back. Approving is the confirmation.
3. **Before the merge, and just before the apply,** the record must still have the same ID and target. If not, nothing moves and the change is planned again. A new ID is another record, which the import doesn't name: see [A record deleted or made again](#a-record-deleted-or-made-again).
4. **The apply** is the other way round from other tunnel changes:
   1. Ansible gives cloudflared the route.
   2. `ansible/tunnel_ready.yml` waits up to a minute for cloudflared to have loaded it and be connected. If it isn't, the record isn't touched.
   3. Terraform changes the record's target in place.

## Why a resource of its own

From the source of the provider the roots pin, cloudflare/cloudflare 4.52.8 (`internal/sdkv2provider/resource_cloudflare_record.go`):

- **Import works, so `allow_overwrite` isn't used.** With `allow_overwrite` the plan would say "create", and the record's old target would show nowhere.
- **The import gives the record its short name** (`app`, not `app.example.net`), and `name` is `ForceNew`. The module's records use the full name, so importing into the module would plan a delete and a create. The record taken over uses the short one.
- **The import doesn't read `content` back.** So the plan can't show the old target or notice that it changed: the worker's own lookups do.
- **Terraform can't let go of one item of a `for_each` without destroying it.** It can for a resource of its own, with a `removed` block.

A console move already imports its record this way (`Generated::MoveFiles`).

The record's comment and tags in Cloudflare stay as they are (`ignore_changes`). Without that, the provider's update clears them.

## A record deleted or made again

The import names the record by its ID, so the change can't finish once the record is deleted or made again in Cloudflare.

- **Before the merge,** the change ends and its pull request is closed. Add the route again.
- **After it,** main has an import that fails every plan of the tenant's root. **Remove the route**, on the change's page and the Tunnel tab, opens a change that takes the stopped one's place. Then add the route again. The Tunnel tab shows the route although no plan could record it.

A merged change is never rejected.

## Until it has finished

Any plan of the tenant's root would move the record, without saying that a site moves or checking that the tunnel serves it. So a takeover that merged and hasn't finished refuses every other change whose plan would move the record, before its merge and after each plan.

Each way the root could stay locked has a way out:

| What is wrong | The way out |
|---|---|
| Something else is left to apply in the root before the merge | The takeover isn't merged: main is planned again first |
| Something else is left to apply after it, such as drift or another change that failed | Remove the route. Terraform never had the record, which the plan proves, so that change merges and runs Ansible without applying a plan. The rest can then go on |
| The same, but the record is where the route needs it | Other changes go on, as their plans leave it alone. Plan again then only finishes the takeover, without applying a plan |
| The same, and Terraform has the record but its target hasn't changed | Set its target in Cloudflare by hand. The refusal gives it |
| The same, but the apply stopped between the import and the update | Delete the record in Cloudflare, then remove the route. The provider never reads that target back, so setting it by hand doesn't help. The hostname is down until it has a record again |
| The tunnel's own instance can't be reached | Retire it. Its tunnel file goes, and the import with it. The takeover is replaced by the retire, also when it was planned again and waits |

A record that Terraform never had and that points to this tunnel stays when the route is removed. The change says to remove it in Cloudflare.

## Going back

| When | What happens to the record | The way back |
|---|---|---|
| The tunnel isn't ready | Untouched | None needed |
| Cloudflare doesn't answer just before | Untouched | None needed |
| The apply stops while it moves | It points here or where it did, and is never deleted | Set its target in Cloudflare to the old one, which the failure names |
| It works, but he wants the old tunnel | He sets the target back in Cloudflare. The Tunnel tab says Drifted | Then remove the route: the record is let go, as it is |
| The route is removed while the record points here, whatever its ID | Deleted. The dialog and the change say so first, with the old target | Point it back first, as above |
| The instance is retired | Deleted with the tunnel while it points here. Refused while it points elsewhere | Remove the route first. If the instance can't be reached, delete the record in Cloudflare and make it again with the target that the refusal gives; the hostname is down in between |

Until the route is removed, the next apply of that tenant points a drifted record here again.

## The console's own hostname

- **His session stays.** The hostname, the cookies and the console are the same; only the way there changes. Cloudflare Access goes by hostname, so its sign-in stays too.
- **The page may stop for a moment** while Cloudflare takes the new target. The old tunnel still runs, so a page that is open can also just go on.
- **The change ends by itself.** The worker doesn't use the tunnel. Opened again, the page says how it ended.
- **If it doesn't come back,** the old target is on the change's page, so note it before approving.
- The change warns when `TRUSTED_PROXIES` doesn't have the tunnel's instance: every visitor would look like it.

## Not in this

- Hostnames in another zone than the tunnel's, bare domains and wildcards.
- Checking that the app answers through the new tunnel before the record moves. The runbook does it by hand. Its certificate is checked ([TUNNEL-ORIGIN-CERT](tunnel-origin-cert.md)).

## Not proven by CI

CI validates and formats the generated file. It never runs a plan with the import, which needs Cloudflare. The first takeover should be a hostname that doesn't matter.

## Acceptance criteria

- [ ] Specs: each kind of record refused or taken over; the order of the apply; nothing moves when the tunnel isn't ready or the record changed; a record made again after the merge has a way out; no other change of the root finishes a takeover; from a locked root to a free one, by removing the route and by retiring a lost instance; a removed route never deletes a record that points elsewhere, nor does a retire.
- [ ] Owner-run: a test hostname moves, is sent back in Cloudflare, and its route is removed with the record left as it is.
