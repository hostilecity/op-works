# CLOUDFLARE-ACCESS-SERVICE: Cloudflare Access as a marketplace service, built with generated Terraform

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml).

- **Requirements:** [`requirements.md`](../../requirements.md) (FR-6.9, FR-2.4, FR-S.2, FR-S.4, FR-S.5, NFR-1).
- **Decisions:**
  - [ADR 0025](../../decisions/0025-cloudflare-access-allow-lists.md) (proposed, for the owner);
  - [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md) (its proposed third exception);
  - [ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md);
  - [ADR 0012](../../decisions/0012-terraform-values-in-git.md).
- **Mockups:** [`services-v3-cf-access-marketplace.html`](../../mockups/console/services-v3-cf-access-marketplace.html), [`services-v3-cf-access-install.html`](../../mockups/console/services-v3-cf-access-install.html), [`services-v3-cf-access.html`](../../mockups/console/services-v3-cf-access.html), [`services-v3-cf-access-host.html`](../../mockups/console/services-v3-cf-access-host.html), [`services-v3-cf-access-policy.html`](../../mockups/console/services-v3-cf-access-policy.html), [`services-v3-cf-access-bypass.html`](../../mockups/console/services-v3-cf-access-bypass.html), [`services-v3-cf-access-remove.html`](../../mockups/console/services-v3-cf-access-remove.html).

## Why (owner, 2026-12-17)

The owner protects hosted applications in the Cloudflare Zero Trust dashboard: an Access application per hostname that requires email verification (One-time PIN) for an allow list of addresses, with bypass rules for some paths, such as webhooks or health checks. The owner wants it as a standalone app in the marketplace. It relies on no other service and replaces nothing.

**How it is built** (owner, 2026-12-17): "Terraform with the emails passed in at plan time. TF is the pattern we are building on."

## Decided

1. **ADR 0025's exception to ADR 0001: approved by the owner on 2026-12-17** (mockup pull request #317). An allow list's addresses live only in the console's database. They are passed to Terraform as a sensitive variable at plan and apply, and are therefore in Terraform state.

## Built (2026-12-17)

The build's two confirmations and its simplest readings, recorded in ADR 0025's "Built":

- **Reusable policies:** the pinned provider, 4.52.8, supports them (`application_id` optional on the policy, `policies` on the application). One reusable policy per list per instance's module call.
- **The identity-provider list's permission:** not confirmed live. Cloudflare's reference for the list names only Access: Organizations, Identity Providers, and Groups › Read; the token is given the granular Access: Identity Providers › Read, and the integration's check, which calls the list, names that fallback if it fails.
- **Offered** on an instance in a new tenant's root only: the first install in a root writes its generated `variables.tf` with the three variables, the last removal writes it back without them.
- **The account ID** is `cloudflare_account_id` in `tf-config/shared.tfvars`, set by the owner; plans of a root with Access are refused until it is.
- **Install** asks for the first allow list only while the console has none; lists are shared, so later installs ask for none.
- **A list no hostname uses** is saved at once (New list, Edit, or its last address), audited as `access_list.saved`: no plan can show it. A list in use is saved by an `access_list` change, as above.
- **The integration's Access reads don't fail the integration:** they are optional results ("Optional: …", the mechanism Cloudflare Tunnel's check uses); a token without the Access permissions still passes for DNS (Request instance keeps its zones); only Cloudflare Access's install is refused, naming the permission.
- **Outside applications** are refused in the dialog against the hostnames the Cloudflare integration's last check listed, and at the plan against a fresh list.
- **New allow list…** in the policy dialogs is a link to the New list dialog.
- **Retire and Move (owner's decision, 2026-12-17, as for Cloudflare Tunnel).** Retiring an instance with Cloudflare Access deletes its `access_control_<vm>.tf` in the same retire change, so the apply destroys its Access applications and policies with the instance (the plan guard allows those deletes for a retire); when it was the root's last access-control file, the change also writes the root's `variables.tf` without Cloudflare Access's variables. A retire is refused while a change of its Cloudflare Access is open. Move is refused while Cloudflare Access is installed: "Remove Cloudflare Access first."
- **The plan guard.** An `access_list` change's plans may only update its lists' Allow policies in place; an `access_control` change's may only change its instances' `module.access_control_<vm>`.
- **An unfinished save.** A list save whose apply ran but didn't finish refuses plans of the roots that use the list until Plan again on it (or a new save) finishes, so no root goes back to the old addresses unseen.

## Defaults (change them in review if wanted)

- **Placement:** installed on the VM whose app the hostnames serve. The VM gets an **Access Control** tab; the marketplace card stays "Cloudflare Access" (owner, 2026-12-17). Hostnames are typed in.
- **Allow lists are console-wide,** shared by every VM with the service.
- **One reusable policy per list** (`op-works: <list>`).
- **Sessions:** 30 minutes, 6 hours, 24 hours (default), 7 days or 30 days.
- **Bypass is for everyone;** no IP or other rules.
- **Removing protection** asks for the hostname typed and a fresh authenticator code before its change opens. The change's approval then asks again, as every approval does.
- **The token:** the existing Cloudflare integration's token gains the two Access permissions (ADR 0025 point 3). One Cloudflare token for every root, with the union of what the console's Cloudflare features need: Zone › Zone › Read and Zone › DNS › Edit on its zones (VM-DNS-ZONE), Account › Cloudflare Tunnel › Edit (CLOUDFLARE-TUNNEL-SERVICE, ADR 0003's amendment), and Account › Access: Apps and Policies › Edit and Account › Access: Identity Providers › Read (CLOUDFLARE-ACCESS-SERVICE, ADR 0025).

## Terraform

**Module** `tf-config/modules/access_control`, with a `terraform test` like the vm module's.

Inputs:
- `account_id`;
- `otp_idp_id`;
- `allow_lists`: `map(list(string))`, `sensitive = true`;
- `hostnames`: a list of `{ hostname, allow, session, bypass }`.

Resources, on the Cloudflare provider pinned in each root (4.52.8 today):
- one reusable Allow policy per list used (`cloudflare_zero_trust_access_policy`, no application, include those emails);
- one shared reusable Bypass-everyone policy;
- per hostname, a self-hosted `cloudflare_zero_trust_access_application`:
  - `allowed_idps = [otp_idp_id]`;
  - `auto_redirect_to_identity = true`;
  - `session_duration` from the input;
  - the list's policy;
- per bypass path, an application on `<hostname><path>` with the Bypass policy.

The build confirms the pinned provider supports reusable policies on applications. If it doesn't, each application gets its own policy for the list, with the same values; the variable and the screens don't change.

**Generated file** `tf-config/tenants/<tenant>/access_control_<vm>.tf` (ADR 0004, named by ADR 0025), with the generated header and checksum:

```hcl
module "access_control_shadetree" {
  source      = "../../modules/access_control"
  account_id  = var.cloudflare_account_id
  otp_idp_id  = var.access_otp_idp_id
  allow_lists = var.access_allow_lists
  hostnames = [
    { hostname = "shadetree.hostilecity.net", allow = "owner-only", session = "24h", bypass = ["/webhooks/*", "/up"] },
  ]
}
```

The three variables are declared, sensitive where needed, in the root's generated `variables.tf`:
- `access_allow_lists`: sensitive, with no default;
- `access_otp_idp_id`;
- `cloudflare_account_id`: from `shared.tfvars`.

**Values the worker passes** (ADR 0012) at every plan and apply of a root with an access-control file:
- `TF_VAR_cloudflare_api_token`, as today;
- `TF_VAR_access_allow_lists`: only the lists that root uses, as JSON;
- `TF_VAR_access_otp_idp_id`: from `GET /accounts/{account_id}/access/identity_providers`, the entry with type `onetimepin`.

If there is no One-time PIN provider, the run is refused: "Add One-time PIN under Zero Trust › Settings › Authentication first." The worker never creates one, and the install dialog says nothing about it.

**The token:** the Cloudflare integration (FR-S.5) gains **Account › Access: Apps and Policies › Edit** and **Account › Access: Identity Providers › Read**. Its check proves both without writing anything. The build confirms the identity-provider list accepts the granular read (Cloudflare's reference lists it); if it doesn't, the token uses **Access: Organizations, Identity Providers, and Groups › Read**.

## Changes

- **Protect, Edit policy, Add or Remove bypass path, Remove protection:** each writes the VM's `access_control_<vm>.tf` through a change. The flow is the usual one:
  1. a pull request;
  2. a plan of the tenant root, with the lists passed in;
  3. approval with a fresh second factor (FR-S.2);
  4. apply from main.

  The catalog check refuses:
  - an invalid hostname;
  - a hostname protected on another VM;
  - an unknown list or an empty one;
  - a bypass path that doesn't start with `/`;
  - a bypass path the hostname already has;
  - a bypass of `/`, `/*` or `*`.
- **An Access application made outside op-works:** before each plan that adds a hostname, the worker lists the account's Access applications. If one for that hostname isn't in the root's state, the change is refused in the dialog and at the plan: "Cloudflare already has an Access application for this hostname, made outside op-works. Remove it in Cloudflare first." There is no import or takeover.
- **Saving an allow list** opens a change with no pull request (ADR 0025 point 2):
  1. the propose run plans, from main as it is, each tenant root whose access-control files use the list, with the new addresses passed in;
  2. the approval needs a fresh second factor and binds to those plans;
  3. the apply runs them;
  4. the list's new addresses replace the old ones in the database only once every apply succeeded.

  Until then the hourly plans use the current addresses. The change page lists the addresses added and removed, from the console, since the plan shows them only as `(sensitive value)`. This is the Terraform counterpart of SERVICES-CHECK-APPROVE: a change of kind `access_list` with no files, whose plans are of main. It is the one new piece of the change flow, and it reuses propose, approve and apply.

## The Access Control tab and its states

The tab shows the access-control file's hostnames, with each one's state from the tenant root's plans:

| State | When | Offers |
|---|---|---|
| Protected | On main, applied, and the last hourly plan has no change for it | Open |
| Drifted | The hourly plan has changes for its resources | A link to the VM's Configuration card, where drift is shown and handled as today |
| Pending | Its change isn't applied | The change's link |

Tiles:
- protected;
- Configuration (from the hourly plan);
- lists;
- login method.

Cards:
- Hostnames, with Protect a hostname;
- Recent runs;
- Allow lists;
- Cloudflare, with the credential as a read-only fact and the generated file's name;
- About, with Remove, off while any hostname on the VM is protected.

The hostname view shows **Checked in this order**:
1. bypass paths, longest first, since Cloudflare applies the most specific path first;
2. the allow list, by One-time PIN;
3. anyone else, blocked.

## Safety

- **Remove protection** (a change): names that anyone on the internet will reach the hostname and that its bypass paths go too. It needs the hostname typed and a fresh second factor.
- **A list's last address:** an empty list lets no one in, so removing it is offered as "remove protection from the hostnames that use it". The dialog lists those hostnames and needs the list's name typed and a fresh second factor. It opens one change for those hostnames' files, and the list is emptied when that change is applied.
- **Bypass of the whole site** (`/`, `/*`, `*`) is refused in the dialog and by the catalog check.
- **Only its own:** Terraform changes only what its state holds; an application made by hand is never touched.
- **Addresses:** none in git, a pull request, a plan's text, a run log or an error report. They are in Terraform state (the state bucket only) and the console's database. State and plan JSON are never logged.
- **Audit:** changes, approvals and runs as today (`run.started`, `run.finished`); list saves as `access_list.saved`, with the addresses before and after.

## Failure and rollback

- **The token lacks a permission:** Install is refused, naming the permission. A plan fails with Cloudflare's error.
- **No One-time PIN provider:** install and plans are refused with the message above.
- **An apply fails part way:** as any apply. The next plan shows what is left, and Retry or Revert work as for any change.
- **Rollback:**
  - for the file, revert the change;
  - for a list, save the previous addresses (the audit entry has them).
- **Hand runs** (`bin/tf`): the lists must be given, for example in the ignored `terraform.tfvars`. Without them the plan fails, since the variable has no default.

## ADRs and requirements to amend

- ADR 0025 (new, proposed), with:
  - ADR 0001's third exception;
  - ADR 0004's new generated file;
  - ADR 0012's worker-passed values.
- FR-6.9 (added, proposed).
- Once this is built: NFR-1 and FR-S.5 (the Cloudflare token's two Access permissions) and `AGENTS.md`'s list of generated files.

## Out of scope (later)

- other identity providers (Google, GitHub);
- device posture;
- service tokens for machine clients;
- Access groups;
- IP-range or country rules;
- Bypass for anything other than everyone;
- importing or taking over Access applications made outside op-works.
