# UBI-ACCEPT: Ubuntu 26.04 end to end

Implementation details for the GitHub issue with this key. Requirements: AC-8.1 to AC-8.5. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

## Scope

A recorded run on the homelab, in the issue, of:

1. **Build.** "Build now" for Ubuntu 26.04 from the Images page; the build passes every gate including Baseline; the image is promoted as Ubuntu's default. Debian's next weekly build runs after it and still passes (AC-8.1).
2. **Request.** A VM requested with Ubuntu 26.04, a service from each role that supports it, and the fleet agent, from release 0.2.0. The merged pull request has the family's guest ID and OVF.
3. **Boot.** The VM boots, grows its root filesystem, has its own machine ID and SSH host keys, takes its account and network from cloud-init, and the console marks it ready (AC-8.2).
4. **Baseline.** UBI-GATES' baseline script (`images/check-baseline.py`) run on the VM passes, before Ubuntu Pro is attached to it; `pro status` unattached; no snapd; needrestart `l` (AC-8.3).
5. **Services.** Docker's and PostgreSQL's checks pass (AC-8.5); a backup and a restore of a PostgreSQL service if `postgres` supports Ubuntu. CI has installed Docker, PostgreSQL and the backup timer on a clone in QEMU (UBI-ROLES), so what is left is what that couldn't show:
   - a backup to the Backup bucket, and a restore of it;
   - the same services with their data on a separate volume;
   - how long a boot takes, before Docker and after it: its role turns `ifupdown-wait-online.service` on where the system has it, beside Ubuntu's own `systemd-networkd-wait-online.service`.
6. **Fleet.** The fleet agent's install, which CI hasn't done on Ubuntu. The host shows in fleet-cmdb with the `ubuntu-26.04` profile and no deviations, linked to fleet #393 (AC-8.3).
7. **Refusals.** A service not supported on Ubuntu is disabled in the form; the API refuses it (AC-8.5).
8. **Independence.** Promoting a second Ubuntu build leaves Debian's default unchanged, and retention keeps each family's current and previous image (AC-8.4).
9. **Unified views.** Screenshots of the Images page with both families, the instances list filtered by Ubuntu, and the Ubuntu instance's page.
10. **Clean up.** The test VM is destroyed through a pull request.

## Edge cases

- The agent's installer accepts Ubuntu 26.04 from release 0.2.0 (fleet #381). If fleet-cmdb serves only older ones, import it there first.
