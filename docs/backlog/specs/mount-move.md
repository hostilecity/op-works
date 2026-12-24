# MOUNT-MOVE: move one mount point from one disk to another

Implementation details for the GitHub issue with this key. Requirements: FR-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md) and its 2026-12-19 amendment. Builds on [VOLUME-DISKS](volume-disks.md) and [VOLUME-ROLES](volume-roles.md). No mockups yet: they come before any view is built.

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

## The worker's part

Built for PostgreSQL's data directory. The owner approved the mockups on 2026-12-24; the screens are built on top of this.

- **The change** (`MountMoveRequest`) is a services change that places one path elsewhere. It is the only one that may: "set at install" stands for every other. Its backup runs before it opens, when the instance has one (`Runs::BackupNowJob`).
- **The play** is `ansible/postgres_move.yml`. `roles/postgres/files/opw-postgres-move.py` does the work on the instance.
- **The apply** (`Runs::DataMove`): the first copy, the merge, the move, then the postgres role, which finds nothing to change.

### Steps on the instance

1. **Check:** the volume is mounted by its label, PostgreSQL answers, and the target has room for the data, 10% and 1 GB.
2. **First copy,** while it runs, to `<place>.moving-<change>`. Then every byte of both is compared, still while it runs. If it fails, nothing is merged.
3. **Wait** up to 10 minutes for any container started with `docker run --rm` on PostgreSQL's networks. It is gone if it is stopped, and it may be a backup. If it still runs then, the move is refused by its name, with nothing stopped.
4. **Stop:** the backups' timers, the running containers on PostgreSQL's networks (not kamal-proxy), then PostgreSQL, which must shut down cleanly.
5. **Last copy.** The files that changed since the comparison are compared again. If the clock was set or the instance restarted meanwhile, all are. PostgreSQL is started on the copy, with no network, to answer for each database.
6. **Switch:** the old folder is renamed, the copy takes its place, and the container is made again. PostgreSQL answers for each database from there: the new place is **accepted**. Until then it runs held: it archives no WAL and never starts by itself. Then the container is made as its role has it, and what uses it starts.

### When it stops halfway

**Until the new place is accepted, everything goes back to the old one. From then on, everything goes forward.** Nothing but PostgreSQL itself has written to the new place before that, so going back loses nothing, and going back later would.

| What happens | How it ends |
|---|---|
| The first copy fails, or main isn't merged | PostgreSQL never stopped. The copy is dropped |
| Anything fails before it is accepted | PostgreSQL and what uses it run from the old place |
| Something fails after it | They run from the new place. What didn't start again is in the log |
| The worker or its connection dies | The move goes on in a systemd unit of its own, and ends as above |
| The script is killed | systemd runs `recover`, which ends it as above |
| It still isn't ended then | A unit of its own tries again every 30 seconds, until it is |
| The instance restarts | The same unit does so at boot. Until it is accepted, PostgreSQL never starts by itself from the new place |

**A volume that isn't mounted** is never taken for empty. PostgreSQL goes back to the old place without the new one's volume. The move stays open until that volume is there and the copy on it is deleted. PostgreSQL is never started where its data isn't.

**Main and the instance can disagree** after the merge. Until the change is done, or a move back is, it can't be rejected, and Rebuild and Retire are refused: the data may still be on the disk that they delete.

If the data is still in the old place after the merge, main names a place it isn't in. The change is then tried again, or a move back to the old place replaces it. A second press finds the data moved and changes nothing.

### The old copy

- It is kept as `<place>.moved-<change>`, which the role doesn't take for a live cluster. No move deletes it.
- `Runs::OldCopyJob` removes it, only when it is asked for, and only while PostgreSQL runs from another place and answers for every database. Until then its volume can't be deleted or detached.
- The daily size check lists every old copy on an instance's disks. One that no change here made is listed and removed the same way (`FoundCopy`).
- A copy on the system disk goes with a rebuild.

### What needs no change

- **pgBackRest:** its path is the one inside the container. Nothing is archived from the new place before it is accepted. Had it been, a move that goes back would leave WAL in the archive under names that the old place uses next, and pgBackRest would refuse all WAL from then on.
- **Docker's wait at boot** (`RequiresMountsFor`) is written once the data is on a volume and removed once it isn't.

### A deploy during the stop

A deploy isn't held off. What it does decides:

- **A container that started before PostgreSQL is stopped** sends the move back, with nothing lost.
- **One that started later** is named in the log. The container it replaces, by Kamal's or compose's labels, isn't started again, so two never run.
- **A deploy that needs PostgreSQL during the stop** fails, as it would whenever PostgreSQL is down.

### Not proven

- pgBackRest with its repository in the bucket: CI's is a folder on the same machine.
- Tens of GB. In CI, 3.7 GB took 28 seconds to copy and compare while PostgreSQL ran, and 6 seconds of stop. The stop grows with what is written during the move, by whole files of up to 1 GB.
- ssh that drops in the middle of the move: CI runs the plays on the machine itself.
- A real instance.

### Proven in CI, with a real PostgreSQL and pgBackRest

- To a volume and back, with rows written all the while. After each: a backup, WAL reaching the archive, and the console's restore test.
- The backup from before any move, with the WAL since, gives back every committed row.
- A Debian VM loses its power as the copy is tried, as the folders are renamed, once PostgreSQL runs from the new place, and once that is accepted. It is also told to restart in the middle, and comes back once without the volume. Each time it comes back in the place the table says, and archives WAL.

## Acceptance criteria

- PostgreSQL's data directory moves from the system disk to a volume and back, and serves the same data each time; the downtime is only the final sync.
- A move to a disk without room, or of a service that isn't installed, is refused before anything changes; a failed copy leaves the service running on its old path.
- The old copy stays until it is removed on purpose; the services file records the new placement, and the install-only rule for new installs doesn't change.
