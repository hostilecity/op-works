# P2-SIZES: size catalog and host capacity

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.1).

## Context

OQ-1 must be answered first: the sizes and the host totals.

## Scope

- `InstanceType` model; seed S, M, L only after the owner picks them.
- Capacity counts reserved vCPU, memory and disk of all instances, including stopped ones.

## Acceptance criteria

- [ ] A request over capacity is refused with the numbers, and one over 80% shows a warning.
- [ ] The catalog and host totals are settings changes recorded in the audit log.

## Notes from implementation

- **OQ-1.** Nothing is seeded. The owner enters the host's totals and the sizes on Settings → Sizes and capacity, which keeps the requirement that the catalog is a setting.
- **Host totals** (`HostCapacity`, one row):
  - the vCPU the operator allows to be reserved (more than the host's threads overcommits), memory, and datastore disk;
  - changing them needs a second factor (`change_host_capacity`), because they decide what requests may reserve;
  - each change is audited with the old and new values (`host_capacity.changed`);
  - until they're set, the check refuses every request.
- **The catalog** (`InstanceType`): name, vCPU, memory and default disk, in GB. Sizes are added, edited in place and removed, each change audited (`instance_type.added`, `changed`, `removed`). A size is only a starting point, so changing one changes no instance.
- **Reserved** sums every current instance, running or stopped. The size is vSphere's, or for an instance not created yet, the plan's planned values, so git-declared VMs count too.
- **`Capacity#check`:**
  - over a total is refused, with reserved + requested against the total;
  - past 80% of a total fits with a warning;
  - `releasing:` is for P2-RESIZE.

  Request a VM (P2-REQUEST) wires it into the form.
- **Overview's Capacity card** shows the same meters for the whole host, whichever project is picked.
- **The meters** are SVG with the fill's width as an attribute, because the CSP drops inline style attributes (`spec/views/inline_styles_spec.rb` fails on any). Each shows the percent, the amounts, and a tick at 80%; past it the fill turns amber and the meter's text says so (owner, 2026-12-11).
- **Settings' tabs** now sit beside the page heading. This also removes the doubled "Settings" heading Integrations had.
