# ADR 0004: A vm module and generated per-instance files

- Status: Proposed; amended by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md) (2026-12-13): the console also writes a new tenant's generated root files and a move's `import_*` and `removed_*` files, and may delete an emptied legacy tenant's whole root (only with an empty state, through a pull request the owner approves); and the vm module is one shape for every VM, created, imported or moved, so `modules/vm/imported` goes (VM-ONE-SHAPE; owner, 2026-12-13)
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
- `lifecycle.prevent_destroy` must be a literal in Terraform, so "protected" cannot be a module input; the console enforces it by refusing any plan that destroys a protected instance (FR-1.2, P2-APPROVE-APPLY).
