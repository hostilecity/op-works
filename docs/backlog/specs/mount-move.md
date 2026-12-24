# MOUNT-MOVE: move one mount point from one disk to another

Implementation details for the GitHub issue with this key. Requirements: FR-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md) and its 2026-12-19 amendment. Builds on [VOLUME-DISKS](volume-disks.md) and [VOLUME-ROLES](volume-roles.md). Mockups, approved by the owner on 2026-12-24: [`mount-move.html`](../../mockups/console/mount-move.html) and the pages it leads to (`mount-move-*.html`).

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
- A failure before the swap leaves the service on its old path and starts it again. Stopping is downtime: approving the change covers it, with no second question (owner, 2026-12-24).
- A database follows the service's backup policy first, as a rebuild does (ADR 0017). An instance without a backup may move anyway, and the dialog says that it has none (owner, 2026-12-24).
- Removing the old copy takes one confirmation: no approval and no name to type (owner, 2026-12-24).

## The worker's part

Built for PostgreSQL's data directory.

- **The change** (`MountMoveRequest`) is a services change that places one path elsewhere. It is the only one that may: "set at install" stands for every other. Its backup runs before it opens, when the instance has one (`Runs::BackupNowJob`).
- **The play** is `ansible/postgres_move.yml`. `roles/postgres/files/opw-postgres-move.py` does the work on the instance.
- **The apply** (`Runs::DataMove`): the first copy, the merge, the move, then the postgres role, which finds nothing to change.

### Steps on the instance

1. **Check:** the volume is mounted by its label, PostgreSQL answers, and the target has room for the data, 10% and 1 GB.
2. **First copy,** while it runs, to `<place>.moving-<change>`. If it fails, nothing is merged, and the copy is dropped. The change can then be tried again or rejected. A copy that couldn't be dropped goes with the next try, or in a run of its own once the change is rejected.
3. **Stop:** the backups' timers, the running containers on PostgreSQL's networks (not kamal-proxy), then PostgreSQL, which must shut down cleanly.
4. **Last copy.** Then every byte of both is compared, and PostgreSQL is started on the copy, with no network, to answer for each database.
5. **Switch:** the old folder is renamed, the copy takes its place, and the container is made again. PostgreSQL answers for each database from there: the new place is **accepted**. Until then it runs held: it archives no WAL and never starts by itself. Then the container is made as its role has it, and what uses it starts.

### When it stops halfway

**Until the new place is accepted, everything goes back to the old one. From then on, everything goes forward.** Nothing but PostgreSQL itself has written to the new place before that, so going back loses nothing, and going back later would.

| What happens | How it ends |
|---|---|
| The first copy fails, or main isn't merged | PostgreSQL never stopped. The copy is dropped |
| Anything fails before it is accepted | PostgreSQL and what uses it run from the old place |
| Something fails after it | They run from the new place. What didn't start again is in the log |
| The worker or its connection dies | The move goes on in a systemd unit of its own, and ends as above |
| The script is killed | systemd runs `recover`, which ends it as above |
| The instance restarts | A unit that is enabled for the time does the same at boot. Until it is accepted, PostgreSQL never starts by itself from the new place |

If the data is still in the old place after the merge, main names a place it isn't in. The change is then tried again, or a move back to the old place replaces it. A second press finds the data moved and changes nothing.

### The old copy

- It is kept as `<place>.moved-<change>`, which the role doesn't take for a live cluster. No move deletes it.
- `Runs::OldCopyJob` removes it, only when it is asked for. Until then its volume can't be deleted or detached.
- A copy on the system disk goes with a rebuild.

### Room

One rule, the script's: the data, 10% and 1 GB. The dialog uses it with the last measurement, so that a disk that is too small isn't offered. The check on the instance decides. When it refuses a disk that measured large enough, it gives both figures.

### What waits

| | While it is applied | After it stopped, merged |
|---|---|---|
| Grow, Resize, Add and Attach volume | Refused | Allowed |
| Back up now | Refused | Allowed |
| Restore, restore test, upgrade, maintenance | Refused | Refused |
| Reboot | Refused | Allowed |
| Try again, the move back, and the move's own backup | | Allowed |

- One that waits for approval holds nothing.
- `DataMoveHold` decides, for the buttons, for their addresses, and again as a backup, a restore, an upgrade or maintenance starts.
- A change that is approved already, and turns the instance off or changes its disks, waits for the move, and the move for it.
- **Backups on their schedule** need nothing here. The script stops their timers before PostgreSQL, waits up to 30 minutes for one that runs, and starts them again at the end. They are persistent, so one that was due meanwhile runs then.

### What needs no change

- **pgBackRest:** its path is the one inside the container. Nothing is archived from the new place before it is accepted. Had it been, a move that goes back would leave WAL in the archive under names that the old place uses next, and pgBackRest would refuse all WAL from then on.
- **Docker's wait at boot** (`RequiresMountsFor`) is written once the data is on a volume and removed once it isn't.

### Not proven

- pgBackRest with its repository in the bucket: CI's is a folder on the same machine.
- Tens of GB: CI moves about 400 MB, and the stop grows with the data, as every byte is compared.
- ssh that drops in the middle of the move: CI runs the plays on the machine itself.
- A real instance.

### Proven in CI, with a real PostgreSQL and pgBackRest

- To a volume and back, with rows written all the while. After each: a backup, WAL reaching the archive, and the console's restore test.
- The backup from before any move, with the WAL since, gives back every committed row.
- A Debian VM loses its power as the copy is tried, as the folders are renamed, once PostgreSQL runs from the new place, and once that is accepted. It is also told to restart in the middle. Each time it comes back in the place the table says, and archives WAL.

## Acceptance criteria

- PostgreSQL's data directory moves from the system disk to a volume and back, and serves the same data each time; the downtime is only the final sync.
- A move to a disk without room, or of a service that isn't installed, is refused before anything changes; a failed copy leaves the service running on its old path.
- The old copy stays until it is removed on purpose; the services file records the new placement, and the install-only rule for new installs doesn't change.
