# VOLUMES-MOCKUPS: an instance's Storage tab, rebuild and detached volumes

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-7.2, FR-7.4. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Scope

- [`docs/mockups/console/storage.html`](../../mockups/console/storage.html): the Storage tab with volumes (size, use, mount, service, last backup), Add a volume, Grow, Rebuild on the current image (kept, replaced, the steps, the backup first and its skip), what happens on retire, and older VMs.
- Screenshots at 1400 px and 390 px on the `pr-screenshots` branch.
