# CLOUDFLARE-ACCESS-SERVICE: Cloudflare Access as a marketplace service

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.9, FR-S.2, FR-S.4, FR-S.5, NFR-1). Decisions: [ADR 0025](../../decisions/0025-cloudflare-access-allow-lists.md) (proposed, for the owner), [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md) (its proposed third exception), [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Mockups: [`services-v3-cf-access-marketplace.html`](../../mockups/console/services-v3-cf-access-marketplace.html), [`services-v3-cf-access-install.html`](../../mockups/console/services-v3-cf-access-install.html), [`services-v3-cf-access.html`](../../mockups/console/services-v3-cf-access.html), [`services-v3-cf-access-host.html`](../../mockups/console/services-v3-cf-access-host.html), [`services-v3-cf-access-policy.html`](../../mockups/console/services-v3-cf-access-policy.html), [`services-v3-cf-access-bypass.html`](../../mockups/console/services-v3-cf-access-bypass.html), [`services-v3-cf-access-drift.html`](../../mockups/console/services-v3-cf-access-drift.html), [`services-v3-cf-access-remove.html`](../../mockups/console/services-v3-cf-access-remove.html).

## Why (owner, 2026-12-17)

The owner protects hosted applications in the Cloudflare Zero Trust dashboard: an Access application per hostname that requires email verification (One-time PIN) for an allow list of addresses, with bypass rules for some paths, such as webhooks or health checks. The owner wants it as a standalone app in the marketplace (2026-12-17: it relies on no other service and replaces nothing).

## For the owner to decide

1. **Approve ADR 0025's exception to ADR 0001:** an allow list's addresses live only in the console's database, and saving a list is applied at once with a fresh second factor, without a pull request. Git holds only the list's name.

## Defaults (change them in review if wanted)

- **Placement:** installed on the VM whose app the hostnames serve, like any other service; the VM gets an **Access Control** tab (the marketplace card stays "Cloudflare Access", owner, 2026-12-17). Hostnames are typed in, so any name in the Cloudflare account can be protected.
- **Allow lists are console-wide,** shared by every VM with the service, and shown on each VM's tab.
- **One reusable policy per list** (`op-works: <list>`), attached to each application that uses it, so saving a list is one API call.
- **Sessions:** 30 minutes, 6 hours, 24 hours (default), 7 days or 30 days.
- **Bypass is for everyone;** no IP or other rules.
- **Removing protection** asks for the hostname typed and a fresh authenticator code before its change opens; the change's approval then asks again, as every approval does.

## The service

Catalog entry (ADR 0009 amendment, ADR 0025 point 6): `name: cloudflare_access`, title "Cloudflare Access", category `security`, icon `shield`, `installed_by: worker` (no Ansible role), `depends_on: []`, `ports: []`. One per VM.

Inputs, in the VM's services file (no address, no secret):

```yaml
cloudflare_access:
  hostnames:
    - hostname: shadetree.hostilecity.net
      allow: owner-only          # an allow list's name; its addresses are in the console
      session: 24h               # 30m, 6h, 24h, 168h or 720h
      bypass: ["/webhooks/*", "/up"]
```

Checked by the catalog at the change's check: each hostname is a valid DNS name, protected on only one VM; each `allow` is an existing list with at least one address; each bypass path starts with `/`, is unique on its hostname, and is not `/`, `/*` or `*`.

**The integration:** a new **Cloudflare Access** integration (FR-S.5) holds the account ID and a token with **Account › Access: Apps and Policies › Edit** and **Account › Access: Identity Providers › Read** only, sealed to the worker (ADR 0025 point 3). Its check proves both without writing anything. The build confirms that the identity-provider list endpoint accepts the granular read (Cloudflare's reference lists it); if it doesn't, the token uses **Access: Organizations, Identity Providers, and Groups › Read** instead.

**The login method is fetched, not asked** (owner, 2026-12-17). On install the worker calls `GET /accounts/{account_id}/access/identity_providers` and takes the entry with type `onetimepin`; its ID is kept on the installed service in the console, not in the services file, and is read again before each apply. If there is none, install is refused: "Add One-time PIN under Zero Trust › Settings › Authentication first." The worker never creates an identity provider. The install dialog says nothing about it. The web app never holds it.

## The policy model and its order

For each protected hostname the worker keeps, in Cloudflare:

- one **self-hosted application** on the hostname, `allowed_idps: [<the One-time PIN provider's ID>]`, `session_duration` from the input, `auto_redirect_to_identity: true`, tag `op-works`, with the list's reusable policy (Allow, include those emails) at precedence 1;
- one **application per bypass path** on `<hostname><path>`, tag `op-works`, with the shared reusable policy `op-works: bypass` (decision Bypass, include everyone).

Cloudflare applies the most specific application path first, so a bypass path wins over the hostname's application. Anyone not on the list is blocked, Cloudflare's default. The hostname view shows this as **Checked in this order**: bypass paths, longest first; then the allow list by One-time PIN; then anyone else, blocked. The order is shown, never edited.

## The Access Control tab and its states (`access_read`)

A worker run, hourly and from Refresh, read-only: it lists the account's Access applications and reusable policies and compares them with main and the console's lists. Per hostname in the services file:

| State | When | Offers |
|---|---|---|
| Protected | An `op-works` application matches main | Open |
| Changed in Cloudflare | It differs from main or the list (session, a bypass app added or removed, an address, the policy detached) | Put back main, Keep Cloudflare's |
| Application missing | Main protects it, Cloudflare has no application | Put back main; an alert fires |
| Pending | The change protecting it isn't applied | The change's link |

Tiles: protected, changed in Cloudflare, lists, login method. Cards: Hostnames (Protect a hostname), Recent runs, Allow lists, Cloudflare (the credential as a read-only fact), About (Remove, off while any hostname on the VM is protected).

## Apply, read and drift

- **Changes** (Protect, Edit policy, Add or Remove bypass path, Remove protection, Keep Cloudflare's) write the VM's services file through a change, one open change per services file as today. Approved with a fresh second factor (FR-S.2), the worker runs `access_apply` (scope `change`) from main: create or update the list policies used, then each hostname's application, then its bypass applications; removals go the other way (bypass applications first). It re-reads each application before writing and refuses one that changed since the change's check.
- **An Access application made outside op-works** for the hostname (no `op-works` tag, no recorded ID): Protect is refused in the dialog, at the change's check and again at apply, saying "Cloudflare already has an Access application for this hostname, made outside op-works. Remove it in Cloudflare first." There is no override and no takeover.
- **Lists** are saved with a fresh second factor and applied at once (`access_apply`, scope `list`): the list's one policy is updated.
- **Drift** is never corrected by the worker. **Put back main** (`access_apply`, scope `put_back`, confirmed) sets the hostname's applications back to main and the list, refusing if Cloudflare changed again since the read the operator saw. **Keep Cloudflare's** opens a change writing Cloudflare's values into the services file (for addresses, it opens the list's dialog with them filled in). Drift that widens access (a bypass path, an address or a longer session added in the dashboard) also lights the bell.

## Safety

- **Remove protection** (a change): names that anyone on the internet will reach the hostname, and that its bypass paths go too; needs the hostname typed and a fresh second factor.
- **A list's last address:** an empty list lets no one in, so removing the last address is offered as "remove protection from the hostnames that use it", listing them, with the list's name typed and a fresh second factor; it opens one change for those hostnames, and the list is emptied when that is applied.
- **Bypass of the whole site** (`/`, `/*`, `*`) is refused in the dialog and by the catalog check, saying to remove protection instead.
- **Only its own:** the worker changes or deletes only applications and policies tagged `op-works` with an ID it recorded.
- **Audit:** every worker run is `run.started` and `run.finished` with its scope and hostnames; list saves are `access_list.saved` with the addresses before and after.
- No email address in git, a pull request, the run log or an error report; logs show list names and counts.

## Failure and rollback

- **The token lacks the permission:** Install is refused with the one permission to add; an apply fails before writing, naming it.
- **An apply fails part way** (Cloudflare error, rate limit): the run stops and says which application; later steps don't run. Creation is protect-first and removal is bypass-first, so a half-applied change never leaves a hostname less protected than both main and the previous state. Retry resumes; Revert opens the inverse change.
- **Cloudflare unreachable:** the tab keeps the last read with its time; nothing is applied.
- **Rollback of a bad policy:** revert the change, or for a list, save the previous addresses (the audit entry has them).
- **Removing the service:** only when no hostname on the VM is protected; it takes the service out of the services file. List policies no VM uses any more are deleted; the console's lists stay.

## ADRs and requirements to amend

- ADR 0025 (new, proposed): addresses in the database, the integration and its scope, what op-works may change; ADR 0001's third exception; ADR 0003's job types `access_read` and `access_apply`; ADR 0009's `installed_by: worker`.
- FR-6.9 (added, proposed). NFR-1 and FR-S.5: the Cloudflare Access integration and its one permission, once this is built.

## Out of scope (later)

Other identity providers (Google, GitHub), device posture, service tokens for machine clients, Access groups, IP-range or country rules, Bypass for anything other than everyone, taking over Access applications made outside op-works, and Access audit logs on the tab (needs another permission).
