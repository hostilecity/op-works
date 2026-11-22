# ADR 0004: A vm module and generated per-instance files

- Status: Proposed
- Decision issue: DEC-04
- Requirements: `FR-0.3`, `FR-1.2`, `FR-2.2`, `FR-2.4`, `AC-0.3`, `AC-1.1`

## Context

`tf-config/virtual_machines.tf` holds six copied `vsphere_virtual_machine` blocks with the same literals, and `dns.tf` one record per VM. A console that edits those files in place would have to parse and rewrite hand-written HCL.

## Decision

- One module, `tf-config/modules/vm/`, creates a VM and its `<name>-vm` A record from name, size, disk, image and network.
- Each instance is one generated file, `tf-config/instances/<name>.tf`, that calls the module. The console writes only files under `tf-config/instances/`, each with a header and a checksum (FR-2.4).
- The existing VMs move into the module with `moved` blocks; each move is a pull request whose plan shows no changes.
- Hand-written files (`dns.tf` for non-VM records, `shadetree_ses.tf`, `shadetree_email.tf`, `providers.tf`, `backend.tf`, `host.tf`) stay as they are and are never edited by the console.

Rejected: parsing and rewriting the existing files (fragile); a separate Terraform root per VM (shared providers and state per VM multiply credentials and plans).

## Consequences

- The generated files are readable by hand and runnable without the console.
- A hand edit to a generated file is detected by its checksum, and the console refuses to overwrite it.
- Moving `tf-config/instances/` into its own directory needs a `module` or root change; the module is called from the root, so `terraform` still runs from `tf-config/`.
