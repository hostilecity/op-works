# TENANT-CREATE: create a tenant with its own VLAN and its own generated root

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-S.7, FR-2.4, NFR-1. Decisions: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), points 3 and 4, on top of [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) section 5's mechanism (as built by ACCESS-SEGMENTS).

Mockups (`docs/mockups/console/`):

- `tenant-new.html`: name and posture, what it creates, and the refusals.
- `tenant.html`: a new tenant's page, with Request VM and Delete.
- `tenant-creating.html`: the creating state, kept as is with "Tenant" wording.

## Scope

- **The form** (`/tenants/new`) takes a **name** and a **posture**. It shows what it creates:
  - the VLAN ID and /28 (`Tenant.next_free`), with the gateway and the 13 VM addresses;
  - the port group and OPNsense interface `t_<name>`, Kea's subnet, the alias `opw_t_<name>`, and the posture's rules and the baseline;
  - the root folder `tf-config/tenants/<name>/` with state prefix `tenants/<name>`.

  When a legacy tenant has the name, the form says so: both show the name, the legacy one tagged Legacy.
- **Refusals** (`TenantRequest#creatable`, checked again under the request lock):
  - the name's shape: `\A[a-z][a-z0-9-]{0,23}\z`;
  - reserved names: `legacy`, `network`, `host`, `new`;
  - a non-legacy tenant has the name, in any state (deleting included). Names hold no underscore, so `t_<name>` is unique whenever the name is;
  - the posture is full: no free VLAN ID or /28 (`Tenant.free_in`), named with its range;
  - one at a time: another tenant creating or deleting, or a tenants-file change open (unchanged from ACCESS-SEGMENTS);
  - the state bucket integration doesn't list `tenants/` among its prefixes (below).

  A full posture's radio is shown disabled with its reason. A name refusal shows under the field.
- **Change 1** (`kind: tenant`, step `create`) writes two things:
  - the tenants file with the new entry, keyed by the plain name;
  - three generated files in `tf-config/tenants/<name>/`, by a new `Generated::TenantRoot`, each with the header and checksum:
    - `backend.tf`: `gcs`, the state bucket's name from the integration, `prefix = "tenants/<name>"`;
    - `providers.tf`: the `vsphere` and `cloudflare` providers as a legacy root's, and `module "placement"` with `tenant_port_group` from `var.tenants["<name>"]` once `interface` is set;
    - `variables.tf`: as a legacy root's after VM-DNS-ZONE, without `cloudflare_zone_id`.

  `Runs::CombinedPlan` covers three roots in order, `host`, `network` and `tenants/<name>`, with one fingerprint. The plan refusals:
  - **host:** port groups only (unchanged);
  - **network:** the VLAN device only (unchanged);
  - **the new root:** no changes at all.

  The apply applies them in that order, holding all three locks. The new root's apply writes its first, empty state.
- **The assignment and change 2** are unchanged (`tenant_assign`, step `assign`), keyed by the tenant's key.
- **`Generated::Writer`** accepts paths under `tf-config/tenants/<name>/` for `instance_*.tf`, `instance_*.services.yml`, `import_*.tf` and `removed_*.tf` (TENANT-MOVE), and the three root files. It still refuses any other file, and any file whose checksum was changed by hand.
- **The state bucket integration** takes a list of prefixes (`projects/`, `tenants/`). Its check lists under each and is refused outside them all. The owner approved widening the service account's IAM condition to both (2026-12-13), as the runbook in `docs/runbooks/console-setup.md` will say. TENANT-RENAME left one prefix, `projects/`, with a hint that legacy state is `projects/<name>`, new tenants' state `tenants/<name>`, and the account must reach both: TENANT-CREATE makes the check accept both prefixes.
- **The legacy roots' hand edit** (moved here from VM-DNS-ZONE by the review of #243, 2026-12-13; owner-accepted in ADR 0023 point 1). This pull request removes `tenant_port_group = var.tenants["<name>"]` from each of the four legacy `providers.tf` and the `tenants` variable from each legacy `variables.tf`, before the first new tenant can be created, so a new tenant called fleet never hands its port group to `projects/fleet`. `Tenants::Roots.reads_tenants?` then becomes the host and network roots only, and `tf-config/bin/tf` passes the tenants file to those alone. Exception: a legacy root holding VMs of an ADR 0021 tenant mapped by TENANT-RENAME (a new tenant keyed by its name, whose VMs are still in `legacy/<name>`) keeps both lines, with a comment naming the tenant, until those VMs have moved out; the pull request lists which roots kept them, and why. Each legacy root must still plan no changes.
- **CI** validates `tf-config/tenants/*/` too (`infra-ci.yml`'s validate loop). The tenants file and the roots' `providers.tf` must agree on the name: a spec renders both.
- **Write its root, for a mapped tenant** (ADR 0023 point 7). TENANT-RENAME's migration maps a project's ADR 0021 tenant into a new tenant of the same name whose VM root isn't written yet. Its page offers **Write its root**: one change (`kind: tenant`, step `root`) with only the three generated files in `tf-config/tenants/<name>/`. Its plan covers that root alone and must show no changes; its apply writes the first, empty state. Until it's applied, Request VM and moves into the tenant are refused ("its VM root isn't written yet").
- **Request VM** (ADR 0023 point 4) on a ready new tenant writes into its root. On a legacy tenant's page it isn't offered.
- **Deleting a new tenant** (ACCESS-SEGMENTS part 5) also deletes the root's three generated files in its last change (step `remove`). It's refused while the root's state holds any resource (a worker run `terraform state list` under the root's lock, recorded on the tenant), while any instance, request or move names the tenant, and while a move's tidy change names its root. A mapped tenant is also refused while a legacy root's `providers.tf` still passes its port group (`tenant_port_group = var.tenants["<name>"]`), checked on main.

## Edge cases

- **A name a legacy tenant has** is allowed. Both rows exist (`fleet`, `legacy/fleet`), and only the new one has network objects.
- **Creating a tenant whose root folder exists on main** (left by hand): refused, naming the folder.
- **Change 1 closed unmerged:** the row goes (as today); no root was written on main.
- **Change 1 merged, its apply stopped after the network project:** "Plan again" re-plans all three roots. The new root's no-change apply is safe to repeat.

## Test notes

- `Generated::TenantRoot` spec: the three files, stable checksums, and `terraform fmt` leaves them unchanged (a CI step over a fixture).
- `TenantRequest` specs for every refusal. One spec shows a new `fleet` created beside `legacy/fleet`.
- `CombinedPlan` spec: three roots in order, the new root's plan must show no changes, and any resource in it is refused.
- On the homelab: create a scratch tenant, request a VM into it, delete both, and record the empty state object.
