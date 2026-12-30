# ONLINE-ONE-CHANGE: an app goes online in one change

Implementation details for the GitHub issue with this key. Requirements: FR-6.8, FR-6.9, FR-6.5. Decisions it rests on: [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md), [ADR 0025](../../decisions/0025-cloudflare-access-allow-lists.md). Screens: [online-new.html](../../mockups/console/online-new.html) and the others beside it, approved by the owner on 2026-12-28. Built (`OnlineRequest`, `ChangeOnline`, `Runs::SignInWork`, and the form on the instance's Overview); what the homelab has to show, at the end of Tests, isn't shown yet. Since the drawings, a tenant can have several rails ([TENANT-RAILS](tenant-rails.md)), and a tunnel serves every zone that the Cloudflare token can edit.

Today a tunnel installs with no hostname, and a sign-in with nothing to protect. Each needs a second change to do anything, and an app in another tenant than its tunnel needs a rule too: up to five changes (F11 of the UX audit, 2026-12-27).

## Drawn

| Page | What it shows |
|---|---|
| `online-start.html` | web-1's Overview: the internet has a row, with Put online |
| `online-new.html` | No tunnel yet: one is made in the same change |
| `online-existing.html` | Through a tunnel in another tenant, whose way to web-1 is allowed in the same change |
| `online-open.html` | No sign-in |
| `online-first-list.html` | A sign-in while there is no allow list |
| `online-ubuntu.html` | web-1 runs Ubuntu, so the new tunnel goes on a Debian instance |
| `online-no-access.html` | The token can't manage sign-ins |
| `online-needs.html` | Cloudflare isn't ready: the reason is in the button's place |
| `online-approve.html`, `online-approve-open.html` | Everything the change does, in one place |
| `online-failed.html` | It stopped partway |
| `online-done.html` | web-1's Overview afterwards |

## Decided by the owner, 2026-12-28

1. **Where it starts:** on the app's own instance. He thinks of the app first, and only there are the port, the sign-in and the tunnel all known.
2. **Where a new tunnel goes** when there is none: on the app's own instance, with others to choose from. It needs no way in from another tenant. ADR 0024 put the owner's own tunnel in a tenant of its own, so the choice stays visible. In a tenant with a public rail that reaches the app, it goes on an instance there, where there is one that can take it.
3. **The sign-in is on to begin with,** by email. An app left open by mistake is worse than one sign-in too many.
4. **When the token can't manage sign-ins,** an app may still go online without one, but None has to be chosen by hand. A public site needs no sign-in.

## The form

- **Hostname:** a name in one of the zones that the tunnel serves, as Add route lists them, its own first. The checks are Add route's and Protect a hostname's, both at once.
- **Port and Origin:** as in Add route. 443 and HTTPS to begin with.
- **Tunnel:** every tunnel that may reach the instance, one on the instance itself first, then one in its tenant. After them, a new one. With none, a new one is chosen.
- **Sign-in:** By email, with an allow list and when it is asked again, or None. With no allow list yet, it asks for the first address, as installing Cloudflare Access does.
- **What has to be allowed:** the list of [SERVICE-REACH](service-reach.md), with its rows, words and refusals. For a new tunnel, what its tenant can't reach yet. For a tunnel in another tenant, one row for the way to the instance. In the same tenant, or on the instance itself, no rule is needed.

## One change

It writes what today's separate changes write, by the same code and with the same checks:

| Part | File | When |
|---|---|---|
| The rules | `access_tenant_<tenant>.tf`, in the network project | Something is missing |
| The sign-in | `access_control_<instance>.tf`, in the app's tenant, and that root's `variables.tf` for its first | By email |
| The tunnel and the hostname | `instance_<tunnel's instance>.tunnel.tf` and `.services.yml`, in the tunnel's tenant | Always |

One pull request. One approval binds every plan and the services check. If any of them changed since, it asks again.

**The order:** the rules, the sign-in, the tunnel, the hostname. **The hostname must never answer before its sign-in is in place.**

- **The sign-in has a plan of its own,** of the app's access-control module alone (`-target`), in one root or in two, and is applied before Terraform or Ansible does anything for the tunnel.
- **In one root** the root's own plan has the sign-in too. What the approval binds to leaves it out there. Once the sign-in is applied, the root is planned again. That plan must be the approved one with nothing of the sign-in left in it, or nothing more is done.
- **Nothing in git says the order.** The first idea was that the hostname's record depends on the sign-in's module. That reference would be in the tunnel's file, and break every plan of its root once Cloudflare Access is removed from the app, or the app is renamed or retired. So the order is the worker's, and its job specs show it (`online_jobs_spec.rb`). A `terraform test` shows that Terraform takes it: the sign-in's module alone, then the whole root, which has only the tunnel's part left (`tf-config/test-online/example`).
- **Once main has the hostname and its sign-in, only finishing the change will do.** It can't be rejected until the sign-in is applied.
- **Whatever became of the change,** no plan that makes or moves the hostname's record is applied, and no play that serves it runs, while main has a sign-in for it that Cloudflare has no application for (`Runs::SignInFirst`). It reads main's files and asks Cloudflare, not the console's own records. The refusal names the way out: finish the change, or put the app's tenant back. In one root, where that would make both in no order, it is a change of the sign-in, which plans the sign-in alone.
- **A hostname that moves from another tunnel** keeps the order of [TUNNEL-ROUTE-TAKEOVER](tunnel-route-takeover.md), after the sign-in.

**The port** is exposed with the change when a rule needs it and it isn't yet. It is exposed once its rules are applied, so rejecting the change before that leaves nothing to take away. Where another rail is in front of the app's, it opens to that one too, as exposing it by itself does, and the change lists it.

## When it stops partway

What is done stays, as for SERVICE-REACH. The page says that the hostname isn't online yet, what is in place, and why it stopped. **Try again** checks it all, asks for approval and does the rest. Before the merge, Reject leaves nothing behind.

If it stops after the hostname's record was made, visitors get Cloudflare's error page, behind the sign-in when there is one.

## When something is missing

| What | What is shown |
|---|---|
| Cloudflare isn't set up or tested, or the token can't make tunnels | The reason in the button's place, linked to Settings |
| The token can't manage sign-ins, or the account has no One-time PIN | By email is off, with the reason and a link. Nothing is chosen, so None is a choice made by hand |
| The instance runs Ubuntu, and there is no tunnel | A new one goes on a Debian instance, and the form says why |
| No Debian instance that could hold it | "A tunnel needs a Debian instance" in the button's place |
| A private tenant's app, and a tunnel in a tenant that isn't protected | That tunnel isn't offered: a private tenant takes traffic from protected ones only (ADR 0024) |
| An app in a legacy tenant | By email is off: Cloudflare Access needs a new tenant |
| Another change is open on the tunnel, the sign-in or the rules | A link to it in the button's place |
| OPNsense lacks an alias | As in SERVICE-REACH |

## Stays as it is

Install Cloudflare Tunnel, Add route, Install Cloudflare Access, Protect a hostname and Expose a port. Bypass paths are added afterwards, on the Access Control tab.

## Tests

- A change with each combination of tunnel (on the instance, in its tenant, in another, new) and sign-in (by email, none): its files, its roots and their order.
- The hostname's record is never made before the sign-in, in one root and in two.
- A failure at each part, what is left, and Try again after it.
- Approval is refused once any of the plans changed.
- Each row of "When something is missing".
- On the homelab, before this is done: one app online with a sign-in through a new tunnel, and one through a tunnel in another tenant. Each is opened from outside while the change is applied, and is never seen without its sign-in.
