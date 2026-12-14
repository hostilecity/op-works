# VOLUME-REBUILD: rebuild an instance on the current image, volumes kept

Implementation details for the GitHub issue with this key. Requirements: FR-7.2, AC-7.1, AC-7.2. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Scope

- **Marker.** The instance file has `rebuild = "<change id>"` watched by a `terraform_data`, and the VM has `replace_triggered_by` on it. A rebuild sets the marker and the current image in one generated change, so the plan replaces the VM only. A plan that would destroy a volume is refused.
- **Backup first.** If the instance has a backup policy, a `backup` run for it starts first and the change request opens only when it succeeds. Skipping takes a fresh second factor and is audited.
- **After the apply.** First boot mounts the volumes by label and enrolls the fleet agent; the worker then runs the instance's services (`service_apply`), and the run is done when they succeed.
- **Not for imported instances** (a file with no `ovf_path`: imported in #102, or moved), which have no image to rebuild from.
