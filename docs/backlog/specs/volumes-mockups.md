# VOLUMES-MOCKUPS: an instance's Storage card, rebuild and detached volumes

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-7.2, FR-7.4. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Scope

- [`docs/mockups/console/storage.html`](../../mockups/console/storage.html): the instance's Settings tab, redrawn in the current instance page (2026-12-19). It has a Storage card beside Size, with the system disk and each volume showing size, mount, use and fill date, and the services with paths on it. Below it: Rebuild on the current image (kept, replaced, the steps, the backup first and its skip), what happens on retire, and older instances.
- [`storage-dialogs.html`](../../mockups/console/storage-dialogs.html): Add volume, Grow and Delete (the name typed and a fresh code), with their refusals; Delete is refused while a service has a path on the volume.
- [`storage-states.html`](../../mockups/console/storage-states.html): no volumes, not measured yet, and changes waiting.
- [`request-volumes.html`](../../mockups/console/request-volumes.html): Request instance's optional Volumes step, and its Services step placing paths on them.
- [`services-v3-install-volumes.html`](../../mockups/console/services-v3-install-volumes.html): the install dialog placing a service's paths on a volume, read-only once installed (VOLUME-ROLES).
- The ADR 0017 amendment of 2026-12-19 (owner): shared volumes, placement at install only, adding from Settings and Request instance, and Delete refused while in use. The Sizes card comes off the Services tab onto the Storage card.
- Screenshots at 1400 px and 390 px on the `pr-screenshots` branch.
