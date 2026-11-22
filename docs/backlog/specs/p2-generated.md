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
