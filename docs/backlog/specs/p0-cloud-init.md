# P0-CLOUD-INIT: first boot with cloud-init from guestinfo

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-0.2, AC-0.1).

## Context

This is the riskiest unknown in the proposal: cloud-init has not been tested against the owner's vSphere host. [ADR 0005](../../decisions/0005-weekly-image-from-iso.md).

## Scope

- Set `guestinfo.metadata`, `guestinfo.userdata` and their encodings through `extra_config` in the `vm` module.
- cloud-init: `growpart` and `resize_rootfs` on, create a swap file sized to memory (capped), set hostname.
- Document what was tried and what worked in `images/README.md`; if guestinfo does not work, write an ADR with the alternative before going further.

## Acceptance criteria

- [ ] A VM deployed from the image with a 60 GB disk boots with a root filesystem of about 60 GB and no manual step (AC-0.1).
- [ ] Hostname and SSH keys come from Terraform-set guestinfo, and a swap file exists after first boot.
