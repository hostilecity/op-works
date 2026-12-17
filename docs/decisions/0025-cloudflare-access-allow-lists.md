# ADR 0025: Cloudflare Access: allow lists in the console's database, applied by the worker

- Status: Proposed, for the owner's approval in the CLOUDFLARE-ACCESS-SERVICE mockup pull request. Makes a third exception to [ADR 0001](0001-git-is-the-source-of-truth.md) and amends [ADR 0003](0003-web-and-worker-split.md) and [ADR 0009](0009-service-catalog-from-ansible-roles.md) as below.
- Decision issue: DEC-25 (CLOUDFLARE-ACCESS-SERVICE)
- Requirements: `FR-6.9`, `FR-S.2`, `FR-S.4`, `FR-S.5`, `NFR-1`

## Context

The owner protects hosted applications with Cloudflare Access: an Access application per hostname that allows a list of email addresses signing in with a one-time PIN, and bypass rules for paths such as webhooks and health checks. The owner wants this as a marketplace app in the console.

Two forces shape it:

- **Email addresses are personal data, and the repository will become public.** Anything in a services file in git would be published with its history, so allowed addresses can't live in git.
- **Access is Cloudflare-side configuration, not software on a VM.** There is no Ansible role to run; the worker changes Cloudflare through its API.

## Decision

1. **Allow lists live in the console's database.** An allow list is a name and its email addresses (`access_allow_lists`, `access_allow_list_members`), shared by every VM with the service. The services file names the list (`allow: owner-only`) and never an address. Each list is one reusable Access policy in Cloudflare (`op-works: <list>`, Allow, include those emails), attached to every application that uses it.
   - Saving a list needs a fresh second factor and is applied at once by a worker run (`access_apply`, scope `list`) that updates that one policy; it opens no pull request. Audited as `access_list.saved` with the addresses before and after, and the run as `run.started` / `run.finished`.
   - Removing a list's last address removes protection from every hostname that uses it, so it needs the list's name typed and a fresh second factor, and opens a change for those hostnames.
   - What is lost working without the console: who is on each list. Cloudflare still has the policy and its addresses, so Access keeps working. Recovery is the console database's backup and restore (ADR 0018).
2. **Everything else is in git.** Which hostnames are protected, each one's list, login method and session duration, and its bypass paths are inputs of the `cloudflare_access` service in the VM's services file, changed through a change and applied by the worker after approval (ADR 0001 as it stands).
3. **Its own token.** A **Cloudflare Access** integration holds a token with **Account › Access: Apps and Policies › Edit** and **Account › Access: Identity Providers › Read**, and nothing else, opened only by the worker (ADR 0003). The first covers applications and reusable policies. The second lets the worker find the account's One-time PIN login method itself (owner, 2026-12-17): at install it lists the identity providers and takes the one of type `onetimepin`; if there is none, install is refused until One-time PIN is added in Zero Trust › Settings › Authentication. The worker never creates an identity provider. If the build finds the list endpoint doesn't accept the granular read, the token uses **Access: Organizations, Identity Providers, and Groups › Read** instead. The integration's check proves the permissions before Install can open a change.
4. **What op-works changes in Cloudflare.** Only applications and policies it made, tagged `op-works` and recorded by ID in the console. Protecting a hostname that already has an Access application made outside op-works is refused until that application is removed in Cloudflare.
5. **Amendment to ADR 0003:** job types `access_read` (hourly and on Refresh, read-only) and `access_apply` (scopes `change`, `list`, `put_back`), each with typed parameters.
6. **Amendment to ADR 0009:** a catalog entry may be `installed_by: worker`: it has no Ansible role and is applied by a worker job through a provider's API. It still has inputs, a check (the read) and an uninstall text.

Rejected: addresses in a worker-side secret (the console couldn't show who is allowed after saving); Cloudflare Access groups kept in the dashboard (addresses edited outside the console, drift on them unseen, and a wider token).

## Consequences

- No email address reaches git, a pull request or a run log; the repository can be published.
- Adding someone to a list takes effect within a minute with no pull request; the fresh second factor and the audit entry stand in for review.
- Drift (a change made in the dashboard) is shown and never corrected silently: Put back main is a worker run the operator starts; Keep Cloudflare's opens a change.
- Implemented by CLOUDFLARE-ACCESS-SERVICE.
