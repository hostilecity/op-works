# MOUNT-MOVE: move one mount point from one disk to another

Implementation details for the GitHub issue with this key. Requirements: FR-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md) and its 2026-12-19 amendment. Builds on [VOLUME-DISKS](volume-disks.md) and [VOLUME-ROLES](volume-roles.md). Mockups, for the owner's review: [`mount-move.html`](../../mockups/console/mount-move.html) and the pages it leads to (`mount-move-*.html`). No view is built before he approves them.

## Goal

A service path placed at install can later move to another disk, in any direction: system disk to volume, volume to volume, or volume to system disk. Until this is built, placement at install is the only placement (owner, 2026-12-19).

## Rough approach

- Started from the Disks screen, as a change for one path of one service on one instance. The target is the system disk or a volume on the same instance, and the folder rule stays the same: `/srv/<volume>/<folder>`, or the path's default on the system disk.
- The worker runs it inside the instance:
  1. Check the target has room for the path's current size, with a margin.
  2. Copy with `rsync -aHAX --numeric-ids` while the service runs.
  3. Stop the service (and what depends on it), then run a final `rsync --delete` pass.
  4. Swap the path: apply the role with the new path recorded in the services file, then start the service.
  5. Keep the old copy, renamed, until the owner removes it from the Disks screen.
- A failure before the swap leaves the service on its old path and starts it again. Stopping is downtime: the change says how much was copied and asks for a confirmation.
- A database follows the service's backup policy first, as a rebuild does (ADR 0017).

## Acceptance criteria

- PostgreSQL's data directory moves from the system disk to a volume and back, and serves the same data each time; the downtime is only the final sync.
- A move to a disk without room, or of a service that isn't installed, is refused before anything changes; a failed copy leaves the service running on its old path.
- The old copy stays until it is removed on purpose; the services file records the new placement, and the install-only rule for new installs doesn't change.
