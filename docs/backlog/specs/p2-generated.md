# P2-GENERATED: generated files with a header and checksum

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.4).

## Context

[ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md)

## Scope

- Render with ERB templates from instance records; header names the generator and the checksum of the body.
- Path allowlist enforced in the writer, with a spec.

## Acceptance criteria

- [ ] Editing a generated file by hand makes the next request for that instance fail with the difference shown.
- [ ] The console never writes outside `instance_*` files under `tf-config/projects/`.

## Notes from implementation

- **`Generated::InstanceFile`** renders one instance's file from its values, in the six hand-written files' shape: a `modules/vm` call plus a `<name>-ipv4` output. The spec compares the body with `instance_sandbox.tf` and `instance_lb.tf` byte for byte, so `terraform fmt` leaves it alone. Every value is validated before rendering (project, a DNS-label name, network, guest ID, whole-number sizes, `fleet_agent` as a literal), so nothing typed can break out of a string or add an argument.
- **The header** says the file is generated and holds `sha256` of the body (every byte after the header). Any change to the body or the header reads as edited. The checksum is unkeyed SHA-256, so it guards against accidental edits, not deliberate ones: anyone can recompute it, and pasting a valid header onto a hand-written file adopts it. That is acceptable because every change still goes through a reviewed pull request.
- **`Generated::Writer`** works in a checkout:
  - It touches only `tf-config/projects/<project>/instance_<name>.tf`, for a configured project, with names as `modules/vm` validates them. It refuses a name the project's other files already declare as a module or a `<name>-ipv4` output (`:conflict`).
  - It never goes through a symlinked folder or onto a symlinked or non-regular file.
  - It writes atomically, to a temporary file in the same folder (0644, fsynced) and then renamed. Right before the rename or delete, it checks again that the folder is the same and the file is unchanged.
  - It overwrites or deletes only a file whose checksum matches. Otherwise it raises `Generated::Refused`, whose reason is `:outside`, `:not_generated` or `:edited`, with a unified diff from what the console would write to what is there.
- **The six existing VMs' hand-written files have no header**, so the console won't change them. To resize one through the console (P2-RESIZE), its file is first converted to the generated form in a pull request whose plan shows no changes.
- **Where it's used.** Request a VM (P2-REQUEST) and Resize and retire (P2-RESIZE) call the writer from the worker when they prepare a pull request, and show `Refused#diff` on the request's page.
