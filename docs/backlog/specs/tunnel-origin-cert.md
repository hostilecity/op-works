# TUNNEL-ORIGIN-CERT: a route never takes a site down because of its app's certificate

Implementation details for the backlog entry with this key. Requirement: FR-6.8. It adds to [CLOUDFLARE-TUNNEL-SERVICE](cloudflare-tunnel-service.md) and [TUNNEL-ROUTE-TAKEOVER](tunnel-route-takeover.md).

## Why

On 2026-12-29 a hostname moved to another tunnel. The app's certificate covered only its internal name. cloudflared checks the public hostname, so it answered 502 and the site was down.

## What is checked

The tunnel's instance connects to the app as cloudflared would, and asks for the public hostname (`ansible/roles/cloudflare_tunnel/files/origins.py`). The rules are those of the cloudflared that the role pins, read in its source at 2026.12.2 (`ingress/origin_service.go`, `tlsconfig/origin_ca.go`):

- it trusts the system's authorities and Cloudflare's own (Origin CA RSA and ECC, and Origin Pull), which are copied from there;
- the hostname must be one of the certificate's alternative names, never only its common name;
- the certificate and its chain must be in date;
- TLS 1.2 or later, with the cipher suites Go offers.

A test fails when the role's version changes, so that the source is read again.

| What is found | What he reads |
|---|---|
| Wrong name | web-1's certificate doesn't cover shop.example.net. Add that name to it, then try again. |
| Expired | web-1's certificate for shop.example.net has expired. Renew it, then try again. |
| Not valid yet | web-1's certificate for shop.example.net isn't valid yet. Replace it, then try again. |
| Not trusted, or without its chain | web-1's certificate for shop.example.net isn't one that Cloudflare Tunnel trusts. Use a public one or Cloudflare's Origin CA, with its whole chain, then try again. |
| Not TLS | web-1 doesn't use HTTPS on port 443. Set shop.example.net's origin to HTTP, or turn on HTTPS there, then try again. |
| The app ends the handshake | web-1 refuses a secure connection for shop.example.net. Check that it has a certificate for that name, then try again. |
| Nothing answers | web-1 doesn't answer on port 443. Check that its app is running and that the port is open to the tunnel, then try again. |

**Only https routes that are new, or go to another instance or port, or were http.** The instance tells that from the routes the role last applied there. An old route's certificate never holds up another change. A tunnel installed by the same change has only new ones. A rebuilt instance has no such record: see [Which routes are served](#which-routes-are-served). An http route is left alone.

## When

1. **In the change's check, before he approves.** A certificate that doesn't fit refuses the change, with Plan again. Nothing answering doesn't refuse it: the firewall rule may not be there yet. The check's summary says that it looks again.
2. **Before the merge.** Neither goes on, and nothing is merged. Only an app that doesn't answer while the change still has rules to add is left to the next look.
3. **After the rules, before anything moves:** before Terraform touches a DNS record, and before cloudflared gets the route. The role looks once more itself just before it writes, also when it is run by hand. A stop here leaves the old route serving. The change is merged, and Plan again goes on with it once the certificate is right.

## A route that isn't the change's own

A change that stops at 3 is merged. If he then rejects it, main still has the route, and a play would serve it. So it stops every other change of that tunnel's instance, which says so: "Another route on this tunnel, shop.example.net, isn't ready. web-1's certificate doesn't cover shop.example.net. Add that name to it, or remove that route, then try again."

**Removing a route is never stopped by this,** or two such routes would keep each other there. The role holds back a route that cloudflared wouldn't take: its hostname keeps the route it had on the instance, or has none. The change's page says which hostname was held back, why, and what brings its route. It is looked at again the next time, and the services check says that the instance differs from main. A rename's tunnel step does the same, so it doesn't stop halfway.

A route that is kept goes to its instance's own address, as main's inventory has it, so it follows a rename. When the inventory has no such instance, the hostname has no route: another instance could have that name by now.

A change keeps main's earlier routes in its record from its first check, so a merged removal that is tried again is still known as one. When that isn't known, as for a change from before this, a refusal gives both ways out.

**Not covered:** an instance that is retired and made again under the same name has the same address, so a kept route leads to the new one.

## Which routes are served

They may not be all of main's. `ansible/tunnel_read.yml` reads them from the instance's record every 5 minutes, and the console keeps them (`TunnelRead#live`).

- **A rebuilt instance is told what was served before.** The install looks at the other https routes of main, holds back those that cloudflared wouldn't take, and says so on the rebuild's page. So does any other change there until the instance has a record again, as stopping would leave every hostname of the tunnel down: only a change's own bad route still stops it.
- **An app that doesn't answer is no reason to hold back there.** Its route may have been served after the last read.
- **What the read says is the instance's own word,** so little of it is used: at most 500 routes are kept, only main's hostnames are passed on, and an old route is kept only where main, or a merged change, led that hostname to the same instance, port and scheme. Else the hostname has no route. When no read has told the console, all of main's routes are served, as before.
- **The app's Overview** says of a hostname whose route isn't served "Not online: its route isn't in place", or "Still goes to db-1: its new route isn't in place". Once services were applied after the last read, it waits for the next one to say so.

The sign-in guard ([ONLINE-ONE-CHANGE](online-one-change.md)) goes by the hostnames in main's file, so it sees one that is held back too.

## Decided here, for the owner to change

- **An app that is down stops the change** at 2 and 3. The old route still serves, so waiting costs nothing, while a certificate that nobody has seen may be the wrong one. It is asked three times, two seconds apart, so a restart doesn't count. After the change's own rules it is asked twelve times, as OPNsense may take a while to know the name in a new alias.
- **An instance in maintenance isn't checked,** as its visitors get the page. A route that came or changed meanwhile is remembered on the tunnel's instance, and is checked when maintenance is turned off. If it isn't right, the page stays and the reason is given. Routes that served before are not checked then.
- **Only a route's removal and a rename hold a route back.** Every other change is refused, with both ways out. Holding back for those too would let a change end as applied while main has a route that isn't live.
- **A renamed instance** is the same app, so its routes aren't checked.

## What the app sends is untrusted

The script prints one word for each route: no certificate, no name in it and no error text. The worker takes only words it knows about routes it asked for, and writes the sentences itself. A connection may take 5 seconds and a handshake 10. OpenSSL limits the size of a certificate chain.

## Acceptance criteria

- [ ] Tests against real TLS servers: each row of the table, Cloudflare's authorities, a chain from the server and from the folder, a slow answer, an app that is back at the next try, and nothing of the app's in the output.
- [ ] Specs: refused in the check, before the merge and after it, with no record moved and cloudflared's configuration not written; only new and changed routes; maintenance.
- [ ] Owner-run: a test hostname whose app's certificate doesn't cover it is refused before approval, and goes through once it does.
