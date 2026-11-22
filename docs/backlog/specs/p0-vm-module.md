# P0-VM-MODULE: one vm module, with sandbox moved into it

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-0.3, AC-0.3).

## Context

Six copied VM blocks in `tf-config/virtual_machines.tf` share literals. [ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md) replaces them with one module so the console can generate one small file per instance.

## Scope

- Module inputs: `name`, `placement` (datacenter, pool, datastore, host; `local.vsphere_placement` in `host.tf`), `network_id`, `num_cpus`, `memory`, `disk_gb`, `guest_id`, exactly one of `ovf_path` (existing VMs) or `template_uuid` (new VMs), optional `guestinfo` (cloud-init metadata and user data, used from P0-CLOUD-INIT), `zone_id`, optional `dns_name`.
- "Protected" is not a module input: Terraform requires `prevent_destroy` to be a literal. The console enforces it on plans instead ([ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md)).
- The instance file is `tf-config/instance_sandbox.tf` for now; [P0-STATE-SPLIT](p0-state-split.md) moves it into `tf-config/projects/fleet/`. Terraform loads only root-directory files, so generated files use an `instance_` prefix rather than a subdirectory.
- Module outputs: `ipv4`, `dns_name`.
- The DNS record uses the existing pattern `<name>-vm` in the hostilecity.net zone.
- Move only `sandbox` here; the other five move in [P1-IMPORT](p1-import.md).
- Existing VMs were deployed from an OVA with `ovf_deploy`; the module must keep accepting that so moving them is a no-op. New VMs clone the Packer template.

## Acceptance criteria

- [ ] `sandbox` is declared as one module call, with `moved` blocks for the VM and its DNS record.
- [ ] `terraform plan` after the move shows no changes, and the plan output is attached to the PR.
