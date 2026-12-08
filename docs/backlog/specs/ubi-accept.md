# UBI-ACCEPT: Ubuntu 26.04 end to end

Implementation details for the GitHub issue with this key. Requirements: AC-8.1 to AC-8.5. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

## Scope

A recorded run on the homelab, in the issue, of:

1. **Build.** "Build now" for Ubuntu 26.04 from the Images page; the build passes every gate including Baseline; the image is promoted as Ubuntu's default. Debian's next weekly build runs after it and still passes (AC-8.1).
2. **Request.** A VM requested with Ubuntu 26.04, a service from each role that supports it, and enrollment if `fleet_agent_since` is set. The merged pull request has the family's guest ID and OVF.
3. **Boot.** The VM boots, grows its root filesystem, has its own machine ID and SSH host keys, takes its account and network from cloud-init, and the console marks it ready (AC-8.2).
4. **Baseline.** UBI-GATES' baseline script run on the VM passes; `pro status` unattached; no snapd; needrestart `l` (AC-8.3).
5. **Services.** Docker's and PostgreSQL's checks pass (AC-8.5); a backup and a restore of a PostgreSQL service if `postgres` supports Ubuntu.
6. **Fleet.** If enrolled, the host shows in fleet-cmdb with the `ubuntu-26.04` profile and no deviations, linked to fleet #393 (AC-8.3).
7. **Refusals.** A service not supported on Ubuntu is disabled in the form; the API refuses it (AC-8.5).
8. **Independence.** Promoting a second Ubuntu build leaves Debian's default unchanged, and retention keeps each family's current and previous image (AC-8.4).
9. **Unified views.** Screenshots of the Images page with both families, the instances list filtered by Ubuntu, and the Ubuntu instance's page.
10. **Clean up.** The test VM is destroyed through a pull request.

## Edge cases

- If enrollment isn't supported yet, step 6 is recorded as waiting on fleet #381 and the issue stays open for it, with the rest closed out in a comment.
