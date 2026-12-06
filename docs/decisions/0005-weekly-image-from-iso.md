# ADR 0005: A weekly image rebuilt from the Debian 13 ISO

- Status: Proposed
- Decision issue: DEC-05
- Requirements: `FR-0.1`, `FR-0.2`, `FR-3.1`, `FR-3.2`, `FR-3.3`, `FR-3.4`, `AC-0.1`, `AC-0.2`

## Context

Images are built by hand (README: install from the ISO, export an OVF, ovftool, `ovf_deploy`). Debian's default layout puts swap after root, which made every disk grow a manual repartition. Cloned VMs share the template's machine ID, which fleet-cmdb warns about. fleet-cmdb's agent supports Debian 13 on x86_64 only, and Debian 11 security support ended on 31 August 2026.

## Decision

- Images are Debian 13, built with Packer's `vsphere-iso` builder from the ISO, with its checksum verified, every week and on demand.
- The disk has one root partition last on the disk and no swap partition; a swap file is made on first boot; cloud-init grows the root filesystem to the disk size and reads its settings from VMware guestinfo.
- Each build clears its machine ID and SSH host keys, pins the fleet agent release and its public key, and is hardened by a CIS-aligned role written in the owner's own words (fleet-cmdb ADR 0010).
- A build becomes default only after passing every gate (harden, scan, test boot) and an approval. A failed build leaves the current default in place. *Amended 2026-12-06: there is no scan gate; hardening and vulnerability results stay in fleet-cmdb (FR-3.2), and the test boot is ADR 0014's.*
- The homelab is a standalone ESXi host. It has no vSphere templates or cloning (both need vCenter), so a build exports the finished VM as one OVA with a SHA-256 file beside it and deletes the build VM, and Terraform deploys new VMs from that OVA with `ovf_deploy`, as it already does for the existing VMs. An OVA is one immutable file per image version, easy to verify, keep and move; Packer writes it directly, so no ovftool step. Packer's vSphere plugin is pinned below 2.2.0, which is the last line that connects to a standalone host. (Found on the first build, #12.)

Rejected: Packer `vsphere-clone` patching last week's template (needs vCenter here as well; also faster, but each image inherits the last one's leftovers; revisit if builds are too slow); ovh/debian-cis scripts (cover Debian 11 and 12, not 13, and use CIS wording).

## Consequences

- Phase 0 must prove cloud-init with guestinfo on the owner's vSphere host before anything is automated (OQ-6).
- VMs on the old images keep the old layout until rebuilt; the disk-resize runbook in the README still applies to them.
- The weekly build needs vSphere capacity for one build VM and one test VM.
