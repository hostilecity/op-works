# HOSTNAME-FIELD: a new instance's hostname is one field, with no `-vm`

Implementation details for the GitHub issue with this key. Requirements: FR-2.2, FR-2.3, FR-6.8, FR-S.6. Part of [REQUEST-STEPS](request-steps.md)'s first step; it takes the place of Name, the line under it and DNS zone.

**What the owner said (2026-12-23):** Name and Zone should be "on the same line, demonstrating how the subdomain, suffix, and zone fit together into a single hostname". Then: "Should the label be "Hostname"? i like 1 but perhaps we drop the `-vm` suffix? try a few more elegant approaches where the name isnt cutoff", and "consider if i added 10 more zones". Asked "1. This design, labelled Hostname? 2. Drop -vm for new instances? The catch is still that a public app can't use the same name as an instance in the same domain.", he answered: "yes looks good, go for it!"

**The field** (`docs/mockups/console/request-steps-states.html`, `#i-zones` to `#i-domain`): one box, labelled Hostname, with no line under it that says the name again.

- **The name** is on top, across the whole width.
- **The domain** is a gray row under it, one line however many there are: ".example.net", or "Choose a domain". It opens in place: a search, "Used here" (domains instances have now, the most used first), then "All domains", the first four and "Show 6 more". The rest of the list holds only what isn't under Used here.
- **No search with five or fewer. With one, it is chosen** and there is nothing to open. With several, none is.
- **"The domain can't be changed later"** shows while the list is open, or once one is chosen.
- **Without JavaScript** the row is a select. The select is always what is sent; the script only puts the list in its place (`hostname_controller.js`).
- **By keyboard:** the row is a button; in the list the arrows, Enter and Escape work, and the focus stays in the search, as in a combobox. With no search, the first domain is highlighted when the list opens, until one is chosen.
- "Domain" replaces "DNS zone" on this form. Settings, Integrations keeps Cloudflare's word.

**A new instance is `<name>.<domain>`, with no `-vm`.** Its file says so (`dns_name`), which `modules/vm`, `modules/cloud-init` and `ansible/inventory.py` took already. **Every instance made before keeps its own:** a file with no `dns_name` still means `<name>-vm`, and nothing rewrites it. A rename follows how the instance is named today: with `-vm` if it has it, without if not. A new instance named `web-vm` has its own name as its DNS name, so renaming it to `shop` suggests `shop`, not `shop-vm`.

**The catch: an instance and a public app can't have one name in one domain.** The instance's record is its private address, the app's its tunnel. `HostnameUse` finds who has a name, and each refusal says who:

| Refused | Where |
|---|---|
| A name that is another instance's DNS name, or that of one requested and not made yet | The request, a rename |
| One a rename still holds | The request, a rename |
| A tunnel route's hostname, on main or in a change that isn't done | The request, a rename |
| A service's public hostname, such as Plausible's, there too | The request, a rename |
| Any other record in Cloudflare | The worker: before it opens the pull request, on Plan again, and before the merge |
| A name that is one of the domains itself, such as `staging` in example.net when staging.example.net is a domain too | The request, a rename |
| A new route, or a service's new public hostname, that is an instance's DNS name | Add route, a service's install and settings, the request's own services |

- A service's public hostname and a route may be the same: that is how the service is opened.
- **Asked again.** A request that fails before its merge no longer holds its name, so another may take it. Plan again refuses it then. The worker looks once more just before the merge: the change then waits for approval again, with the reason. New public hostnames in a change of services are looked at the same way.
- **A wildcard record** (`*.example.net`) refuses nothing, since the instance's own record comes first. Review says that the domain has one, as Cloudflare's last connection test found it: the read that proves the token reads DNS asks for it, so it costs no more.
- One main has already isn't refused again when something else changes.
- **Reserved:** `localhost`, which is every machine's own address, and `wpad` and `isatap`, which browsers and Windows look up by themselves. With `-vm` these did no harm. `www`, `mail`, `ns1` and the like aren't reserved: they are refused only where the domain has such a record.
