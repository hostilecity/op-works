# ADR 0014: The image test boot is a throwaway VM the worker makes with Terraform, outside git

- Status: Proposed
- Decision issue: #36 (P3-GATES)
- Requirements: `FR-3.2`, `AC-3.2`
- Relates to: ADR 0001 (an exception), ADR 0005, ADR 0008

## Context

Each weekly build must be tested on a throwaway VM before it can become default (FR-3.2): it boots, cloud-init runs, the disk grows, and the pinned fleet agent release downloads and passes its signature check. ADR 0001 says the console changes infrastructure only through merged pull requests. A test VM that lives for minutes, depends on nothing and is destroyed whatever happens doesn't fit that path, as Packer's build VM (ADR 0005) doesn't.

## Decision (owner, 2026-12-05)

- **Terraform, in a scratch root.** The worker applies `tf-config/test-boot` in the build's workspace, with local state, then destroys it, whatever the result. The root uses `modules/vm` and `modules/cloud-init` as a requested VM does, so the test runs the real creation path. It is never in the state bucket and never planned or applied from a pull request. The VM is `test-<image version>`, on the protected network (amended 2026-12-08: beside the console's preseed server, on the legacy protected /24 until an images tenant exists, ADR 0021; amended 2026-12-23: or on the port group `IMAGE_BUILD_NETWORK` names, which a VM of the same kind, `check-<image version>`, checks before each build), with a 20 GB disk (the image's is 10 GB), no DNS record (`modules/vm`'s `dns_record = false`), and no agent token.
- **Results through guestinfo.** `modules/cloud-init`'s `test_disk_gb` turns on test mode: the enroll script downloads and verifies the release without installing it, and once cloud-init has finished a unit writes one line of JSON, gate by gate, to `guestinfo.opworks.test` with `vmware-rpctool`. The worker reads it, and whether the guest tools run (it booted), over the vSphere API. Nothing needs a network path into the VM, and nobody signs in to it.
- **Outcome.** An image becomes built only when every gate passes. A failure marks the build failed with the gate named, raises an alert, and leaves the default unchanged (AC-3.2). A VM that can't be destroyed fails the build too, saying so.

- **A baseline gate** (amended 2026-12-27, UBI-GATES). The test VM is also compared with its family's baseline: `images/check-baseline.py` and `images/baselines/<family>.yml`, which `tf-config/test-boot` puts in its user data and which no image has. It fails a build only for a family whose `baseline_gate` is true in `console/config/image_families.yml`. For any other, the build's log says what differs. cloud-init's recoverable warnings pass, and are recorded on the image and in the log.

Rejected:
- `govc import.ova`: simpler, but it skips `modules/vm` and the cloud-init module, which is most of what a new VM depends on.
- SSH from the worker: needs a path from the worker to the VM and a key on it.

## Consequences

- The vSphere account needs the privileges to create and destroy VMs, which Terraform already needs.
- A worker stopped mid-test loses the local state and leaves the VM: its run's recovery fails the image, and the VM is removed by hand (named `test-<version>`). The README says how.
- `modules/vm`'s record moved to `cloudflare_record.this[0]`, with a `moved` block, so existing VMs see no change.
