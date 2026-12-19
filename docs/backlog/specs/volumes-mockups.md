# VOLUMES-MOCKUPS: the Disks screen, rebuild and unattached volumes

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-7.2, FR-7.4. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Scope

- [`disks.html`](../../mockups/console/disks.html): the top-level **Disks** screen (owner, 2026-12-19). It lists every instance's system disk and every volume, attached or not, with size, mount, use and fill date, and the services with paths on each.
- [`disks-dialogs.html`](../../mockups/console/disks-dialogs.html): growing a system disk; adding, growing and deleting a volume (Delete takes the name typed and a fresh code, and is refused while a service has a path on the volume); and attaching an unattached volume to any current instance. Each dialog has its refusals.
- [`disks-states.html`](../../mockups/console/disks-states.html): the screen filtered to one instance (where the Disk signal and the disk-fill alert link), not measured yet, changes waiting, and unattached only.
- [`storage.html`](../../mockups/console/storage.html): the instance's Settings tab, redrawn in the current instance page. Size changes vCPU and memory only. Rebuild on the current image (kept, replaced, the steps, the backup first and its skip), what happens on retire, and older instances are as before.
- [`request-volumes.html`](../../mockups/console/request-volumes.html): Request instance's optional Volumes step, which adds new volumes or attaches unattached ones, and its Services step placing paths on them.
- [`services-v3-install-volumes.html`](../../mockups/console/services-v3-install-volumes.html): the install dialog placing a service's paths on a volume, read-only once installed, and with no Storage section on an instance without volumes (VOLUME-ROLES).
- The ADR 0017 amendment of 2026-12-19 (owner): shared volumes, placement at install only, one Disks screen, Request instance's Volumes step (new or attach), Delete refused while in use, explicit attach to any instance, and `disk.EnableUUID`. The Sizes card comes off the Services tab onto the Disks screen.
- Screenshots at 1400 px and 390 px on the `pr-screenshots` branch.
