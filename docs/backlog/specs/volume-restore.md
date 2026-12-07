# VOLUME-RESTORE: restore a volume from a snapshot into a new volume and swap it in

Implementation details for the GitHub issue with this key. Requirements: FR-7.5, AC-7.4. Decisions: [ADR 0017](../../decisions/0017-persistent-volumes.md), [ADR 0007](../../decisions/0007-backups-with-restic.md).

## Scope

- **Choose.** The Storage tab lists a volume's snapshots from both targets (time, size, target). The operator picks one.
- **Restore.** A change request adds a volume `<name>-restore-<date>` of the same size, attached to the same VM. After its apply, a `restore` run has restic restore the snapshot's paths into it, using the VM's read key; a database is restored from its dump into a fresh data directory on it.
- **Swap.** A second change request swaps the two volumes' mounts (the restored one becomes `/srv/<name>`), with the service stopped and started around it. The replaced volume stays, detached in the list, until deleted on its own.
- **Never in place.** Nothing restores over a volume in use.
