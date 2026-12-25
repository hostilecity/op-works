# ADR 0004: A vm module and generated per-instance files

- Status: Proposed; amended by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md) (2026-12-13): the console also writes a new tenant's generated root files and a move's `import_*` and `removed_*` files, and may delete an emptied legacy tenant's whole root (only with an empty state, through a pull request the owner approves); and the vm module is one shape for every VM, created, imported or moved, so `modules/vm/imported` goes (VM-ONE-SHAPE; owner, 2026-12-13); **amended by ACCESS-PORTS, approved by the owner on 2026-12-16 (merged in pull requests #299 and #302; mockups #284): the console writes one access file per tenant, `tf-config/projects/network/access_tenant_<name>.tf`, and deletes the `access_<name>.tf` files of a tenant's VMs when it migrates them into it** (below); **amended by [ADR 0025](0025-cloudflare-access-allow-lists.md), approved by the owner on 2026-12-17 (CLOUDFLARE-ACCESS-SERVICE): the console writes an instance's `access_control_<vm>.tf` in a new tenant's root, and that root's generated `variables.tf` with or without Cloudflare Access's variables** (below)
- Decision issue: DEC-04
- Requirements: `FR-0.3`, `FR-1.2`, `FR-2.2`, `FR-2.4`, `AC-0.3`, `AC-1.1`

## Context

`tf-config/virtual_machines.tf` holds six copied `vsphere_virtual_machine` blocks with the same literals, and `dns.tf` one record per VM. A console that edits those files in place would have to parse and rewrite hand-written HCL.

## Decision

- One module, `tf-config/modules/vm/`, creates a VM and its `<name>-vm` A record from name, size, disk, image and network.
- Each instance is one generated file, `tf-config/projects/<project>/instance_<name>.tf`, that calls the module. The console writes only `instance_*` files under `tf-config/projects/`, each with a header and a checksum (FR-2.4).
- The existing VMs move into the module with `moved` blocks; each move is a pull request whose plan shows no changes.
- Since VM-ONE-SHAPE (ADR 0023 point 9) the module is one shape for every VM, created, imported or moved: `vsphere_virtual_machine.this` and `cloudflare_record.this[0]`, `ovf_deploy` and `datacenter_id` only at creation (ignored afterwards), a required `disk_label` (`"disk0"` created, `"Hard disk 1"` imported or moved, as state holds it), and `disk` managed for every VM, so Terraform grows any VM's disk. Its `moved` blocks map the old `modules/vm/imported` addresses; that module is gone. The console refuses any plan that changes a VM's disks beyond growing one.
- Hand-written files (`dns.tf` for non-VM records, `shadetree_ses.tf`, `shadetree_email.tf`, `providers.tf`, `backend.tf`, `host.tf`) stay as they are and are never edited by the console.

Rejected: parsing and rewriting the existing files (fragile); a separate Terraform root per VM (shared providers and state per VM multiply credentials and plans).

## Consequences

- The generated files are readable by hand and runnable without the console.
- A hand edit to a generated file is detected by its checksum, and the console refuses to overwrite it.
- Generated files sit directly in their project's root (`tf-config/projects/<project>/`, ADR 0010), named `instance_<name>.tf`, because Terraform loads only the `.tf` files in the root directory, not its subdirectories. The prefix is what marks them as the console's. (Changed from `tf-config/instances/` while building P0-VM-MODULE, #11.)
- ACCESS-PORTS (approved by the owner, 2026-12-16): the network project's generated kinds are `access_tenant_<name>.tf`, a tenant's rules (header and checksum as every generated file), and `access_<name>.tf` for a VM still on a legacy /24, as ADR 0016 had them. The console deletes a tenant's VMs' `access_<name>.tf` in the one change that moves their rules into the tenant's file (`access_migrate`), and deletes a tenant's file when its last rule goes. Hand-written files there stay the owner's.
- CLOUDFLARE-ACCESS-SERVICE (ADR 0025, approved 2026-12-17): `tf-config/tenants/<tenant>/access_control_<vm>.tf`, a call of `modules/access_control` naming each protected hostname's allow list, never its addresses, with the header and checksum. The first in a root writes the root's generated `variables.tf` again with `cloudflare_account_id`, `access_otp_idp_id` and the sensitive `access_allow_lists`; the last one's removal writes it back without them. Only in a new tenant's root: a legacy root's `variables.tf` is hand-written.
- VOLUME-DISKS (ADR 0017, as built 2026-12-20): an instance file also declares its volumes, each a `vsphere_virtual_disk` with `prevent_destroy`, and the module attaches them. A retired instance's volumes move to `volumes_<instance>.tf` in the instance's own root (`tf-config/projects/<project>/` or `tf-config/tenants/<tenant>/`), with the header and checksum.
- INSTANCE-RENAME (owner, 2026-12-22): a rename writes an instance's generated files under its new name and deletes the old ones, in one commit. The instance file, its tunnel file and its access-control file each end with a `moved` block from the old name's module, and its tenant's access file has one for each of its aliases, so Terraform keeps every object. The blocks go with each file's next write. Terraform refuses a module that a `moved` block says has gone, so a change that uses the old name again in that root writes those files without the blocks.
- TUNNEL-ROUTE-TAKEOVER (2026-12-23, approved by the owner, 2026-12-24): an instance's tunnel file may also declare DNS records that were there before their routes, each a `cloudflare_record` of the root's own with an `import` block, and a `removed` block with `destroy = false` for one it lets go. The import block stays as long as the route, and does nothing once the record is in state. The `removed` block goes with the file's next write.
- `lifecycle.prevent_destroy` must be a literal in Terraform, so "protected" cannot be a module input; the console enforces it by refusing any plan that destroys a protected instance (FR-1.2, P2-APPROVE-APPLY).
