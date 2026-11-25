# P0-IMAGE-LAYOUT: Packer image for Debian 13 with a growable disk

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-0.1).

## Context

The manual image (README steps 1 to 6) puts swap after root, which blocked every disk grow. [ADR 0005](../../decisions/0005-weekly-image-from-iso.md).

## Scope

- `images/debian13.pkr.hcl` using the `vsphere-iso` builder, with a preseed file that partitions one ext4 root, no swap.
- Install `cloud-init`, `open-vm-tools`, `cloud-guest-utils` (growpart).
- Generalise at the end: truncate `/etc/machine-id`, remove `/var/lib/dbus/machine-id`, SSH host keys, cloud-init state, logs.
- Variables for vSphere connection come from the environment, never the repository.
- Record `packer version` and the builder plugin version in `images/README.md`.

## Acceptance criteria

- [ ] `packer build` exports one OVA, with a SHA-256 file, whose disk has one root partition last and no swap partition, with the ISO checksum verified.
- [ ] A VM deployed from the OVA had an empty `/etc/machine-id` in the image and generates new SSH host keys.
