# CLOUDFLARE-ACCESS-SERVICE: Cloudflare Access as a marketplace service on the tunnel's VM

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.9, FR-S.2, FR-S.4, FR-S.5, NFR-1). Decisions: [ADR 0025](../../decisions/0025-cloudflare-access-allow-lists.md) (proposed, for the owner), [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md) (its proposed third exception), [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Mockups: [`services-v3-cf-access-marketplace.html`](../../mockups/console/services-v3-cf-access-marketplace.html), [`services-v3-cf-access-install.html`](../../mockups/console/services-v3-cf-access-install.html), [`services-v3-cf-access.html`](../../mockups/console/services-v3-cf-access.html), [`services-v3-cf-access-host.html`](../../mockups/console/services-v3-cf-access-host.html), [`services-v3-cf-access-policy.html`](../../mockups/console/services-v3-cf-access-policy.html), [`services-v3-cf-access-bypass.html`](../../mockups/console/services-v3-cf-access-bypass.html), [`services-v3-cf-access-adopt.html`](../../mockups/console/services-v3-cf-access-adopt.html), [`services-v3-cf-access-drift.html`](../../mockups/console/services-v3-cf-access-drift.html), [`services-v3-cf-access-remove.html`](../../mockups/console/services-v3-cf-access-remove.html).

**Blocked by CLOUDFLARE-TUNNEL-SERVICE** (its mockup pull request, branch `cloudflare-tunnel-mockups`, isn't on main yet, so `issues.yml` can't name it; add it to `blocked_by` once it merges). This issue uses its edge VM, its routes and its Cloudflare integration.

## Why (owner, 2026-12-17)

Today the owner protects hosted applications in the Cloudflare Zero Trust dashboard: an Access application per hostname that requires email verification (One-time PIN) for an allow list of addresses (only the owner's today), with bypass rules for some paths, such as webhooks or health checks. The owner wants it managed from the marketplace, next to the tunnel that serves those hostnames.

## Decisions proposed (for the owner)

1. **Where it lives: (a) a marketplace item on the edge VM, with its own tab (recommended).** The card is offered only on a VM with the Cloudflare tunnel installed (`requires: cloudflare_tunnel`). Once installed, the VM gets a **Cloudflare Access** tab listing the tunnel's routes, each with its Access state, and a view per hostname. It installs nothing on the VM. Alternatives: (b) a "Protect with Cloudflare Access" toggle per route inside the tunnel tab: fewer screens, but the tunnel tab would carry two services' actions and the allow lists would have no home; (c) a tenant-level item: Access isn't per tenant, and a hostname's tenant is its target's, not the tunnel's.
2. **Where the addresses live: the console's database (recommended, ADR 0025 option A).** The services file names a list (`allow: owner-only`); its addresses are rows in the console's database, saved with a fresh second factor and applied at once. Alternatives: (B) a worker-side secret holding the list (git names the secret; the console can't show the list after saving); (C) Cloudflare Access groups made once in the dashboard, with only the group in git (addresses edited in the dashboard; needs the groups Read permission too).
3. **One reusable policy per list.** Each list is one reusable Access policy in Cloudflare (`op-works: <list>`), attached to each application that uses it, so saving a list is one API call however many hostnames use it.
4. **Removing protection** asks for the name typed and a fresh authenticator code before its change opens, and the change's approval asks again, as every approval does. Alternative: only the approval's code.

## The service

Catalog entry (ADR 0009 amendment, ADR 0025 point 6): `name: cloudflare_access`, title "Cloudflare Access", category `networking`, icon `shield`, `installed_by: worker` (no Ansible role), `requires: cloudflare_tunnel` (same VM), `ports: []`. One per VM.

Inputs, in the edge VM's services file (no address, no secret):

```yaml
cloudflare_access:
  otp_login_method_id: 00000000-0000-0000-0000-000000000000
  hostnames:
    - hostname: shadetree.hostilecity.net
      allow: owner-only          # an allow list's name; its addresses are in the console
      session: 24h               # 30m, 6h, 24h, 168h or 720h
      bypass: ["/webhooks/*", "/up"]
```

Checked by the catalog at the change's check: each hostname is one of this VM's tunnel routes on main or in the same change; not the console's own hostname; each `allow` is an existing list with at least one address; each bypass path starts with `/`, is unique on its hostname, and is not `/*`, `*` or `/`.

## The policy model and its order

For each protected hostname the worker keeps, in Cloudflare:

- one **self-hosted application** on the hostname, `allowed_idps: [otp_login_method_id]`, `session_duration` from the input, `auto_redirect_to_identity: true`, tag `op-works`, with the list's reusable policy (Allow, include those emails) at precedence 1;
- one **application per bypass path** on `<hostname><path>`, tag `op-works`, with the shared reusable policy `op-works: bypass` (decision Bypass, include everyone).

Cloudflare applies the most specific application path first, so a bypass path wins over the hostname's application. Anyone not on the list is blocked, which is Cloudflare's default. The hostname view shows this as **Checked in this order**: bypass paths, longest first; then the allow list by One-time PIN; then anyone else, blocked. The order is shown, never edited.

## The tab and its states (`access_read`)

A worker run, hourly and from Refresh, read-only: it lists the account's Access applications and reusable policies and compares them with main and the console's lists. Per route:

| State | When | Offers |
|---|---|---|
| Protected | An `op-works` application matches main | Open |
| Changed in Cloudflare | It differs from main or the list (session, a bypass app added or removed, an address, the policy detached) | Put back main, Keep Cloudflare's |
| Application missing | Main protects it, Cloudflare has no application | Put back main; an alert fires |
| Has an app op-works didn't make | An application for the hostname without the tag or a recorded ID | Adopt |
| Not protected | No application | Protect |
| Pending | The change protecting it isn't applied | The change's link |

The console's own hostname is never listed. Tiles: protected of routes, changed in Cloudflare, lists, login method. Cards: Hostnames, Recent runs, Allow lists, Cloudflare (the credential as a read-only fact), About (Remove, off while any hostname is protected).

## Apply, read and drift

- **Changes** (Protect, Edit policy, Add or Remove bypass path, Remove protection, Adopt, Keep Cloudflare's) write the services file through a change, one open change per services file as today. Approved with a fresh second factor (FR-S.2), the worker runs `access_apply` (scope `change`) from main: create or update the list policies used, then each hostname's application, then its bypass applications; removals go the other way (bypass applications first, then the hostname's application). It re-reads each application before writing and refuses one that changed since the change's check.
- **Protect before publish.** When one change adds a tunnel route and protects it, the Access application is applied before the tunnel's DNS step, so the hostname is never public first.
- **Lists** are saved with a fresh second factor and applied at once (`access_apply`, scope `list`): the list's one policy is updated.
- **Drift** is never corrected by the worker. **Put back main** (`access_apply`, scope `put_back`, confirmed) sets the hostname's applications back to main and the list, refusing if Cloudflare changed again since the read the operator saw. **Keep Cloudflare's** opens a change writing Cloudflare's values into the services file (and for addresses, opens the list's dialog with them filled in). Drift that widens access (a bypass path, an address or a longer session added in the dashboard) also lights the bell.

## Adopt

For a hostname whose application op-works didn't make (the owner's, from the dashboard): the tab shows it read-only in the same order view. **Adopt** (`access_adopt`, purpose `adopt_access_app`) reads the application and its policies and maps them: session → session; one Allow policy whose includes are only emails, with One-time PIN as the only login method → an allow list (an existing list with the same addresses, or a new one named in the dialog); applications on more specific paths with a Bypass-everyone policy → bypass paths. Anything else (a Require or Exclude rule, another login method, a Block or Service Auth policy, groups, IP ranges) refuses Adopt and names it. It needs the hostname typed and a fresh second factor; it saves the list, records the application IDs and opens a change with the mapped inputs. At apply the worker re-reads, refuses if anything changed, then tags and updates the applications **in place** (never delete and recreate), so the hostname is never unprotected.

## Safety

- **Remove protection** (a change): names that anyone on the internet will reach the hostname, and that its bypass paths go too; needs the hostname typed and a fresh second factor (decision 4).
- **A list's last address:** removing it would leave the list empty, which lets no one in, so it is offered as "remove protection from the hostnames that use it", listing them, with the list's name typed and a fresh second factor; it opens one change for those hostnames, and the list is emptied when that is applied.
- **Bypass of the whole site** (`/*`, `*`, `/`) is refused in the dialog and by the catalog check, saying to remove protection instead.
- **Only its own:** the worker changes or deletes only applications and policies tagged `op-works` with an ID it recorded.
- **Audit:** every worker run is `run.started` and `run.finished` with its scope and hostnames; list saves are `access_list.saved` with the addresses before and after; Adopt is `access.adopted` with the application IDs.
- No email address in git, a pull request, the run log or an error report; logs show list names and counts.

## Failure and rollback

- **The token lacks the permission:** Install is refused with the one permission to add; an apply fails before writing, naming it.
- **An apply fails part way** (Cloudflare error, rate limit): the run stops and says which application; the next steps don't run. Because creation is protect-first and removal is bypass-first, a half-applied change never leaves a hostname less protected than both main and the previous state. Retry resumes; Revert opens the inverse change.
- **Cloudflare unreachable:** the tab keeps the last read with its time; nothing is applied.
- **Rollback of a bad policy:** revert the change (the usual way), or for a list, save the previous addresses (the audit entry has them).
- **Removing the service:** only when no hostname is protected; deletes the `op-works` reusable policies and the console's lists.

## ADRs and requirements to amend

- ADR 0025 (new, proposed): addresses in the database, the token's scope, what op-works may change; ADR 0001's third exception; ADR 0003's job types `access_read`, `access_apply`, `access_adopt`; ADR 0009's `installed_by: worker` and `requires`.
- FR-6.9 (added, proposed). NFR-1: the tunnel integration's token gains Access: Apps and Policies › Edit, once this is built.

## Out of scope (later)

Other identity providers (Google, GitHub), device posture, service tokens for machine clients, Access groups, IP-range or country rules, Bypass for anything other than everyone, Access for hostnames not served by this tunnel, Access audit logs on the tab (needs another permission), and the console's own hostname.
