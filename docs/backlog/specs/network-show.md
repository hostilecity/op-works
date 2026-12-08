# NETWORK-SHOW: show an instance's network on its page and the resize form

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.2).

## Context

Request a VM chooses the network (#124). Review R124-4 noted that nothing shows it afterwards. The mockup is part of ACCESS-MOCKUPS.

## Scope

- Show the instance page's Network row and the resize form's network (read-only) from the instance's generated values: `ChangeRequest.generated_values(instance)["network"]`, or public when the key is missing.
- A hand-written file shows the `network_ids.<key>` it declares, or nothing.

## Acceptance criteria

- [ ] A generated instance shows its network (public for a request from before the choice); a hand-written one shows what its file declares or nothing.
- [ ] The resize form shows the network read-only, and a resize keeps it.
