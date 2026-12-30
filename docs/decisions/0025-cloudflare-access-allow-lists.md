# ADR 0025: Cloudflare Access as generated Terraform, allow-list addresses passed in at plan time

- Status: **Approved by the owner on 2026-12-17** (mockup pull request #317, merged, and the build of CLOUDFLARE-ACCESS-SERVICE). The owner decided on 2026-12-17: "Terraform with the emails passed in at plan time. TF is the pattern we are building on." Makes a third exception to [ADR 0001](0001-git-is-the-source-of-truth.md), names a new generated file for [ADR 0004](0004-generated-terraform-and-vm-module.md), and adds values the worker passes for [ADR 0012](0012-terraform-values-in-git.md), as below. Built as below, with the build's findings under "Built".
- Decision issue: DEC-25 (CLOUDFLARE-ACCESS-SERVICE)
- Requirements: `FR-6.9`, `FR-2.4`, `FR-S.2`, `FR-S.4`, `FR-S.5`, `NFR-1`

## Context

The owner protects hosted applications with Cloudflare Access: an Access application per hostname that allows a list of email addresses signing in with a one-time PIN, and bypass rules for paths such as webhooks and health checks. The owner wants this as a marketplace app in the console, built the way the console already changes infrastructure: generated Terraform, planned, approved and applied.

Email addresses are personal data, and the repository will become public, so the allowed addresses can't be in git.

## Decision

1. **Generated Terraform.** A VM's Access configuration is one generated file in its tenant's root, `access_control_<vm>.tf` (ADR 0004: a file the console writes, with the generated header and checksum). It calls a small module, `tf-config/modules/access_control`, with the VM's protected hostnames, each one's list name, session duration and bypass paths. The module uses the Cloudflare provider every root already has (pinned in each root's lock file). It creates:
   - one self-hosted Access application per hostname;
   - one Access application per bypass path, on the more specific path, with a Bypass policy for everyone;
   - one reusable Allow policy per allow list in use (`op-works: <list>`).

   Every change to the file goes through the normal change flow: pull request, plan, approval with a fresh second factor, apply from main. (Amended by [ADR 0006](0006-operator-authentication.md), 2026-12-22: see FR-S.2 for when a new code is needed.)
2. **Addresses stay out of git (third exception to ADR 0001).** An allow list's addresses live only in the console's database (`access_allow_lists`, `access_allow_list_members`); the generated file names only the list.
   - **Passed at plan time.** At every plan and apply of a root that uses lists, the worker passes them as one **sensitive** variable (`TF_VAR_access_allow_lists`, a map of list name to addresses). Plan output and run logs show `(sensitive value)`.
   - **No default.** The variable has no default, so a hand run without it fails at plan instead of emptying a list.
   - **Terraform state holds the addresses,** as it holds any value a resource is given. State lives only in the state bucket and is never committed; state and plan JSON are never logged (the existing rule).
   - **Saving a list** has no git diff, so it is a change with no pull request:
     - its propose run plans each root that uses the list from main as it is, with the new addresses;
     - the approval binds to those plans with a fresh second factor;
     - the apply runs the approved plans, and the new addresses become the list's current ones only when every apply succeeds.

     This is the Terraform counterpart of SERVICES-CHECK-APPROVE's check of main. The console doesn't have it yet for Terraform roots; it is the one new piece of the change flow this needs. A save is audited as `access_list.saved`, with the addresses before and after, and its runs as `run.started` / `run.finished`.
   - **Without the console,** who is on each list is lost. Cloudflare and the state still have the addresses, so Access keeps working, and a hand run can take them from the state's policy. Recovery is the console database's backup and restore (ADR 0018).
3. **The token.** The existing **Cloudflare** integration's token gains **Account › Access: Apps and Policies › Edit** and **Account › Access: Identity Providers › Read**, on the one account. Every root's `cloudflare` provider already gets that token from the worker as `TF_VAR_cloudflare_api_token` (ADR 0012).
   - One integration per provider is the existing pattern (FR-S.5); a second token would need a second provider in each root.
   - One Cloudflare token for every root, with the union of what the console's Cloudflare features need: Zone › Zone › Read and Zone › DNS › Edit on its zones (VM-DNS-ZONE), Account › Cloudflare Tunnel › Edit (CLOUDFLARE-TUNNEL-SERVICE, ADR 0003's amendment), and Account › Access: Apps and Policies › Edit and Account › Access: Identity Providers › Read (CLOUDFLARE-ACCESS-SERVICE, ADR 0025).
   - The integration's check proves both permissions before Install can open a change.
   - If the build finds that the identity-provider list doesn't accept the granular read, the token uses **Access: Organizations, Identity Providers, and Groups › Read** instead.
4. **The login method is looked up, never asked** (owner, 2026-12-17). Before each plan of a root with Access, the worker lists the account's identity providers and passes the ID of the one of type `onetimepin` as `TF_VAR_access_otp_idp_id` (not a secret).
   - If there is none, install and plans are refused until One-time PIN is added in Zero Trust › Settings › Authentication (since moved by Cloudflare: Zero Trust › Integrations › Identity providers). The worker never creates one.
   - A Terraform data source would do if the pinned provider could find a provider by type. It can only look one up by name, so the worker's lookup is the simpler choice.
   - The account ID is a plain value in `shared.tfvars` (ADR 0012).
5. **Existing applications are refused.** Before each plan that adds a hostname, the worker lists the account's Access applications. If one for that hostname isn't in the root's state, the change is refused: "Cloudflare already has an Access application for this hostname, made outside op-works. Remove it in Cloudflare first." There is no import or takeover.
6. **Drift** is what the tenant root's hourly read-only plan finds, shown like any other drift on the VM's Configuration card. There is no separate read job.

Rejected:
- writing Access through the API from worker jobs: a second way to change infrastructure beside Terraform;
- addresses in git: published with the repository;
- addresses in a worker-side secret: the console couldn't show who is allowed after saving.

## Built (CLOUDFLARE-ACCESS-SERVICE, 2026-12-17)

- **Reusable policies on the pinned provider (4.52.8): supported.** Its `cloudflare_zero_trust_access_policy` takes `application_id` as optional (without it the policy is the account's, reusable), and `cloudflare_zero_trust_access_application` lists policies by ID (`policies`). So each list is one reusable policy, `op-works: <list>`, per instance's module call (two instances using one list each have their own, with the same addresses).
- **The identity-provider list's permission: not confirmed live.** Cloudflare's permission list has the granular **Access: Identity Providers › Read**, but the reference page of `GET /accounts/{account_id}/access/identity_providers` names only **Access: Organizations, Identity Providers, and Groups › Read** (or Write). The build had no token to try. The token is given the granular read; the integration's check calls that very list, so a token it doesn't serve fails the check, and the check's failure names the fallback, **Access: Organizations, Identity Providers, and Groups › Read**, as point 3 says.
- **The Access reads are optional results of the check (prefixed "Optional:", as Cloudflare Tunnel's):** a token without the Access permissions still passes the Cloudflare integration, so DNS and Request instance's zones are unaffected; the failed reads are shown as such, and only Cloudflare Access's install is refused, naming the permission.
- **The check can't tell Read from Edit** for Apps and Policies without writing, which it never does: it proves the token lists applications, and the first apply proves Edit.
- **Where it is offered:** an instance in a new tenant's root (`tf-config/tenants/<tenant>/`), whose generated `variables.tf` declares the three variables. The first install in a root writes `variables.tf` with them, and the last removal writes it back without, so a root without Access needs no allow lists. A legacy root's hand-written `variables.tf` is never edited (ADR 0004), so a legacy instance isn't offered it.
- **The account ID** is `cloudflare_account_id` in `tf-config/shared.tfvars`; the worker refuses a plan of a root with Access until it is set. The integration's check records the zones' account, which the tab names.
- **The plan guard:** an `access_list` change's plans may only update its lists' Allow policies in place; an `access_control` change's plans its instances' `module.access_control_<vm>` alone (`-target`), so nothing else that main has for the root holds it up. Once merged it is never rejected: it is finished, or another change of the same instance takes its place, whose plan has all that main has. If that one ends unmerged, the first is open again in the same transaction, so main never has a sign-in that no open change brings. One that was changed back on GitHub ends when it is tried again. A change that would take away a sign-in that main has and the console doesn't know, as after a restored backup, is refused before anything is pushed. Protect takes only a hostname in a zone that the token can edit, as Cloudflare refuses any other when it is applied. Anything else in an `access_list` change's plans is refused, for the owner to apply first. A hostname that loses its sign-in is always named on the approval, also when Cloudflare has none for it and the plan does nothing. A change that puts an app online (ONLINE-ONE-CHANGE) plans the app's module alone and may only add to it or put it back, never take anything away. A hostname that main protects isn't brought online, by any change, before Cloudflare has its application (`Runs::SignInFirst`). For this the worker opens the Cloudflare token on a services run of an instance with a tunnel, and it asks Cloudflare only when main protects one of its routes. An application made elsewhere for a path of the hostname refuses it as one for the hostname does.
- **Retire and Move (owner, 2026-12-17):** a retire deletes the instance's access-control file in the same change (and the root's Access variables with its last), so its Access goes with it; a move is refused while Cloudflare Access is installed.
- **The audit:** a save's addresses before and after are in its `access_list.saved` entry only; the change's own `change_request.proposed` entry names the list, not its addresses.
- **Outside applications** are refused in the Protect and Add bypass path dialogs against the hostnames the integration's last check listed, and at the plan by a fresh list from Cloudflare, for every application the plan would create, a bypass path's included.

## Consequences

- Every plan of a root with Access, the hourly one included, depends on the identity-provider read (point 4): while Cloudflare refuses it or is unreachable, those plans fail before Terraform runs.
- A list save that applied in some roots and not others is unfinished: until it is planned again and applied, or the list is saved again, plans of the roots that use the list are refused, so no root goes back to the old addresses unseen.
- No email address reaches git, a pull request, a plan's text or a run log. They are in Terraform state and the console's database.
- The marketplace shows Cloudflare Access as a card though it is no Ansible role: it is installed when the VM's `access_control_<vm>.tf` exists.
- Adding someone to a list takes a plan and an approval, like any change.
- NFR-1's Cloudflare scope grows by the two Access permissions once this is built.
- Implemented by CLOUDFLARE-ACCESS-SERVICE.
