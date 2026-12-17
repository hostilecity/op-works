# ADR 0025: Cloudflare Access: allow lists in the console's database, applied by the worker

- Status: Proposed, for the owner's approval in the CLOUDFLARE-ACCESS-SERVICE mockup pull request. Makes a third exception to [ADR 0001](0001-git-is-the-source-of-truth.md) and amends [ADR 0003](0003-web-and-worker-split.md) and [ADR 0009](0009-service-catalog-from-ansible-roles.md) as below. Builds on CLOUDFLARE-TUNNEL-SERVICE (its integration and the `edge` tenant).
- Decision issue: DEC-25 (CLOUDFLARE-ACCESS-SERVICE)
- Requirements: `FR-6.9`, `FR-S.2`, `FR-S.4`, `FR-S.5`, `NFR-1`

## Context

The owner protects hosted applications with Cloudflare Access today, set up by hand in the Zero Trust dashboard: an Access application per hostname that allows a list of email addresses (today only the owner's) signing in with a one-time PIN, and bypass rules for paths such as webhooks and health checks. The owner wants this managed from the console's marketplace, beside the Cloudflare tunnel that serves those hostnames.

Two forces shape it:

- **Email addresses are personal data, and the repository will become public.** The owner plans to publish op-works. Anything in a services file in git would be published with its history, so the allowed addresses can't live in git, and once committed they can't be taken back out of history.
- **Access is Cloudflare-side configuration, not software on a VM.** There is no Ansible role to run; the worker changes Cloudflare through its API, as it changes DNS records for the tunnel.

## Decision

1. **Allow lists live in the console's database (option A, proposed).** An allow list is a name and its email addresses (`access_allow_lists`, `access_allow_list_members`). The services file names the list (`allow: owner-only`) and never an address. Each list is one reusable Access policy in Cloudflare (`op-works: <list>`, Allow, include those emails), attached to every application that uses it.
   - Saving a list (adding or removing an address) needs a fresh second factor and is applied at once by a worker run (`access_apply`, scope `list`) that updates that one policy; it opens no pull request. Audited as `access_list.saved` with the addresses before and after, and the run as `run.started` / `run.finished`.
   - Removing a list's last address removes protection from every hostname that uses it, so it is the same confirm as Remove protection (the names typed, a fresh second factor) and opens a change for those hostnames.
   - What is lost working without the console: who is on each list. Cloudflare still has the policy and its addresses, so Access keeps working, and the policy can be edited in the dashboard (shown as drift once the console is back). Recovery is the console database's backup and restore (ADR 0018).
   - Rejected for now, for the owner to choose instead: **(B) a worker-side secret** holding the addresses (a service secret named in git): nothing readable in git, but the console couldn't show who is allowed after saving, which makes the list hard to review; **(C) Cloudflare Access groups defined once in the dashboard** (for example `owner`), with only the group's name or ID in git: the console never sees an address, but the addresses are edited in the dashboard, drift on them can't be shown, and resolving a group by name needs `Access: Organizations, Identity Providers, and Groups › Read` as well.
2. **Everything else is in git.** Which hostnames are protected, each one's list, login method and session duration, and its bypass paths are inputs of the `cloudflare_access` service in the edge VM's services file, changed through a change and applied by the worker after approval (ADR 0001 as it stands).
3. **The token's scope.** The worker uses the Cloudflare tunnel integration's token (CLOUDFLARE-TUNNEL-SERVICE), extended with **Account › Access: Apps and Policies › Edit** and nothing else. It covers applications and reusable policies. It does not cover identity providers or groups, so the One-time PIN login method's ID is an install input (not a secret) and Access groups aren't used. The integration's check proves the permission before Install can open a change. The web app never holds the token (ADR 0003).
4. **What op-works changes in Cloudflare.** Only applications and policies it made or adopted, each tagged `op-works` and recorded by ID in the console. An application it didn't make is never overwritten by an apply; **Adopt** takes it over through a change, after the hostname is typed and a fresh second factor, and is refused if the application has a rule op-works can't express. The console's own hostname is never managed from the console (its sign-in sits behind it, FR-S.3).
5. **Amendment to ADR 0003:** job types `access_read` (hourly and on Refresh, read-only), `access_apply` (scopes `change`, `list`, `put_back`) and `access_adopt`, each with typed parameters.
6. **Amendment to ADR 0009:** a catalog entry may be `installed_by: worker`: it has no Ansible role and is applied by a worker job through a provider's API. It still has inputs, a check (the read), and an uninstall text. It may require another service on the same VM (`requires: cloudflare_tunnel`).

## Consequences

- No email address reaches git, a pull request, a run log or Activity's text beyond the audit record; the repository can be published.
- Adding someone to a list takes effect within a minute and needs no pull request, so the list is the one part of Access that isn't reviewed in GitHub; the fresh second factor and the audit entry stand in for that review.
- Drift (a change made in the dashboard) is shown and never corrected silently: Put back main is a worker run the operator starts; Keep Cloudflare's opens a change.
- Implemented by CLOUDFLARE-ACCESS-SERVICE, after CLOUDFLARE-TUNNEL-SERVICE.
