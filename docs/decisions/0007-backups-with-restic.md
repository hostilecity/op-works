# ADR 0007: Backups with restic and write-only VM keys

- Status: Proposed
- Decision issue: DEC-07
- Requirements: `FR-5.1`, `FR-5.2`, `FR-5.3`, `FR-5.4`, `AC-5.1`, `AC-5.2`, `AC-5.3`, `NFR-2`

## Context

fleet-cmdb and Shadetree take nightly dumps to an off-machine mount and run restore drills, but nothing is offsite and nothing is immutable. A compromised VM holding a key that can delete its own backups defeats the backup. The common 3-2-1 rule of thumb (three copies, two kinds of storage, one offsite) is the target shape.

## Decision

- Each VM runs restic from a systemd timer, encrypting on the VM, to a local mount and to one S3-compatible bucket (Backblaze B2 or Amazon S3, OQ-2).
- Each VM's offsite key can write and list but not delete. Pruning runs in the worker with a separate key, on a schedule.
- Restore tests run after each backup by default and check data, not just exit codes.
- Object Lock is deferred: restic's prune deletes objects, which a lock forbids, so it needs a spike first.

Rejected: provider-side snapshots of whole VM disks (large, not application-consistent for databases); Object Lock now (conflicts with prune until designed).

## Consequences

- Retention is enforced by the worker's prune, so a stopped worker means growing buckets, not lost data.
- The console never sees plaintext backup data; it only records run results.
- The restic repository password per VM is a secret the worker holds and the backup service installs.

## Amendment (owner, 2026-12-06)

- The offsite target is a Google Cloud Storage bucket the owner creates by hand, through restic's native `gs:` backend (OQ-2). "Write and list but not delete" maps to Storage Object Creator plus Storage Object Viewer for each VM's service account; the worker's prune key has Storage Object Admin. Soft delete on the bucket keeps pruned or deleted objects for a window, which covers a misused prune key without Object Lock.
- restic removes its lock files at the end of a backup, which a key without delete can't do. The connection test checks that restic only warns and the snapshot is written; the worker's maintenance run removes stale locks before pruning. If restic refuses instead, the fallback is restic's REST server in append-only mode in front of the bucket.
- Volumes (ADR 0017) are backed up as paths, except data directories of roles that keep a database, which are taken by `pg_dump`.
