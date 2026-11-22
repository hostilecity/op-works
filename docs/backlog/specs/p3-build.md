# P3-BUILD: scheduled weekly image build

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.1).

## Context

[ADR 0005](../../decisions/0005-weekly-image-from-iso.md). Screen: [Images](../../mockups/console/images.html).

## Scope

- `image_build` job type running `packer build` from the current commit of `images/`.
- Default schedule Sunday 03:00; skipped weeks raise an alert.

## Acceptance criteria

- [ ] A scheduled build runs without a person and its page shows the recorded facts and log.
- [ ] A build whose ISO checksum does not match stops before installing.
