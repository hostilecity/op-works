# DNS-TTL: an instance's DNS record lives 5 minutes

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md) section 9. Built; it reaches each tenant as [below](#reaching-every-tenant).

OPNsense follows an instance by its DNS name. With a record that lives an hour, its rules can point at an address the instance left an hour ago.

## What it changes

`ttl` in `modules/vm`, from 3600 to 300. Every tenant's root then plans an update of each instance's record, in place, and nothing else. No instance restarts and no address changes. A tunnel's hostnames aren't touched: they are proxied, and Cloudflare sets theirs.

New instances have it from the merge on.

## Reaching every tenant

**Nothing shows as wrong in between.** The hourly plans see the difference, but a record's time to live isn't one that the console shows (`Runs::Drift::IGNORED`): no "Changed outside", no "Not as it should be". So nothing offers to put it right either, and one command asks for it instead:

```sh
ssh <user>@<the console> 'docker exec -e ACTOR=<your sign-in email> $(docker ps -qf label=service=console -f label=role=web | head -1) bin/rails tenants:apply_main'
```

It opens **one change for all of them**, a Put it back that holds a list of tenants, with one approval. It prints each tenant with how many other differences the last plan found, then the change's number. On 2026-12-28 that is **eight**: seven tenants and the old `platform` root, with eleven instances between them. The page lists them by tenant:

> **DNS records remembered for 1 hour → 5 minutes**
>
> shop: web-1.example.net, db-1.example.net

- **Anything other than the DNS time** is in a box of its own at the top, "2 other differences", by tenant. With none, the page says "Nothing else changes".
- **A tenant that can't be planned is left out,** named on the page with why, and never holds up the rest. Run the command again for it later.
- **Each tenant is planned and checked by itself,** by the rules of its own Put it back. If one tenant's plan is another at the apply, or a tenant drops out, the change asks again with nothing applied.
- **Its apply waits its turn** in every one of its tenants: for an earlier apply there to end first, and a later one waits for it.
- **Try again** after an apply that stopped partway plans only the tenants that are left, and those left out before.
- **One at a time:** while such a change is open, another isn't opened, and it is in each of its tenants' Activity.
- **It needs `ACTOR`,** since it is that operator's change.
- **A tenant that can't have one now** is named by the command with the reason, such as a change that is merged and not applied. Finish that, then run the command again. With `-e SINCE=<when you first ran it>` it leaves out the tenants that are done. The time is UTC unless it names a zone: `2026-12-28T18:00`, or `2026-12-28T13:00-05:00`.
- **Do it soon after the merge.** Until it is applied, in each tenant:
  - its next change of one instance, such as a resize, takes the other instances' records along and lists them by address, `ttl 3600 → 300`;
  - growing, deleting or detaching a volume, a rebuild, a rename, a move and Cloudflare Access are refused, since each may only change its own thing. Where the console can put that right, the page says so and offers Put it back, which does this for that tenant alone.
- **No move or rename should be under way** at the merge.

**Changes that wait for approval** ask once more after the merge, as after any that touches `tf-config/modules/`: what their plan was made from has changed. Merged together with RAILS-WALL and TENANT-RAILS, they ask once for all three.

## The way back

Revert the pull request and run the command again. The page then says "5 minutes → 1 hour" the same way.

## Done when

- Each root's plan updates only the records' `ttl`.
- On the homelab, OPNsense has an instance's new address within 10 minutes of its record changing: 5 for the record, and 5 for OPNsense to look again (Firewall → Settings → Advanced, Aliases Resolve Interval, 300 seconds when it is empty).
