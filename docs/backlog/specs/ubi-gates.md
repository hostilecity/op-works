# UBI-GATES: gates per family, with a baseline gate

Implementation details for the GitHub issue with this key. Requirements: FR-8.4, FR-3.2, AC-8.1, AC-8.3. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md), amending [ADR 0014](../../decisions/0014-image-test-boot.md).

## Scope

- **Every family's builds are test-booted** by `tf-config/test-boot` with the family's guest ID, with the same gates (`boots`, `cloud_init`, `disk`, `agent`, `cleanup`) plus **`baseline`**.
- **The baseline check** is a script baked into neither image: cloud-init runs it on the test VM from the test boot's user data, and it reports through guestinfo like the other gates.
  - **Ubuntu** (fleet-cmdb's B1 to B8):
    - `/etc/os-release` is `ubuntu` `26.04`;
    - the kernel metapackage is `linux-generic`, with no `-hwe-` package;
    - `apt-get indextargets` and the sources files list only the three suites and three components;
    - no snapd;
    - needrestart's effective mode is `l`, read the way fleet-cmdb reads it: explicit settings first, then the apt hook;
    - the Pro client's status file says not attached (the same file fleet-cmdb reads; `pro status` may call Canonical's contract server);
    - unattended-upgrades' effective origins, from `apt-config dump`, are the security and release pockets only, and never `-updates` (owner, 2026-12-25): a security fix can need a package from the release pocket;
    - the only swap is `/swapfile`, which `modules/cloud-init` makes on every instance (owner, 2026-12-25): no swap partition and no other swap file, such as the installer's `/swap.img`;
    - AppArmor is enabled;
    - unattended-upgrades is enabled.
  - **Debian:** its package sources match fleet-cmdb's `debian-13.yml` (the suites, the components, and the hosts Debian's archive and the two vendor repositories use).

  Each failure names the check and what it found: "snapd installed", or "source resolute-backports".
  What isn't read as it must be, such as a sources file with a line it doesn't know, is a difference too.
- **`check-clone.sh`** branches on `os-release` for the checks that differ by distribution: the build user's removal unit, and the netplan file instead of `/etc/network/interfaces`.
- **The Images page** shows the baseline gate with the other gates (UBI-MOCKUPS).

## Where it is

- `images/check-baseline.py` is the check, and `images/baselines/<family>.yml` what it compares with: fleet-cmdb's values, and under `system:` those it has beside its package sources, with this repository's own (swap, where updates install from).
- `baseline_gate` in `console/config/image_families.yml` turns the gate on: true for Ubuntu, false for Debian. Off, the test VM is given neither the check nor the baseline. Before Debian has it on, the check is run by hand on an instance of its newest image.
- Infra CI runs the check in a Debian and an Ubuntu container, after the hardening role, and in Ubuntu's before it. The Ubuntu spike's workflow runs it on a clone of an image built from the template, and again once snapd and backports are put back.

## What only the ESXi host can prove

- That the user data, now about a third larger, reaches the VM through the host's guestinfo.
- The recorded builds under Test notes.

## Edge cases

- **`cloud-init status`.** On 26.04 it may report `degraded done` for deprecation warnings. The `cloud_init` gate passes on `done` and fails on `error`. `degraded` passes with its warnings recorded on the image, so a real failure is never hidden as a warning; UBI-SPIKE says which warnings to expect.
- **NTS without egress.** If chrony can't reach its sources, the clock may be wrong when the agent gate checks a signature. The gate's failure message says to check the time source (OQ-13).
- **The baseline copy.** The gate's copy of fleet-cmdb's baseline is a file here (`images/baselines/<family>.yml`), synchronised by hand with fleet-cmdb's file (UBI-FLEET). A test asserts that each family has one, and that it names fleet-cmdb's file and the commit it was last compared with.
- **A Debian image that fails the new gate.** Its current build fails the gate if its sources differ from fleet-cmdb's file. That is found, and fixed in UBI-HARDEN, before the gate is turned on for Debian. The gate is turned on per family by a flag in `config/image_families.yml`, so Debian's weekly builds never fail on the day it lands.

## Test notes

- Specs: the gate's results recorded per family, each failure message, and the flag.
- A recorded build of each family that passes.
- A deliberately broken Ubuntu build (snapd left installed) that fails the baseline gate.
