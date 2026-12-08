# OPS-CONSOLE-RECOVERY: rebuild the console VM from git and the Backup bucket

Implementation details for the GitHub issue with this key. Requirements: NFR-2. Answers OQ-4's recovery part (2026-12-08): a runbook, no standby VM, and no reliance on ESXi snapshots.

## Scope

- **`docs/runbooks/console-recovery.md`,** written for the owner at a workstation with the repository, Terraform, the state bucket's credentials and the age identity for backups:
  1. Confirm the console VM is really gone or unusable, and that nothing else is applying (the state lock).
  2. `terraform apply` in `tf-config/projects/platform/` for `instance_console.tf` only, with the current Packer OVA. The VM is protected (FR-1.2), so a replacement is a deliberate taint or a removed-then-imported VM, written out step by step.
  3. Redeploy the console with Kamal from main (`deploy.yml`'s steps, run by hand).
  4. Restore the console's database from the newest backup in the Backup bucket, using the existing hand-restore steps (`console-setup.md`, "Restoring by hand").
  5. Check: `/health`, the worker's heartbeat, a dry-run plan, and that no run is left "running".
- **The console's own backup** uses the `backup_agent` service like any instance (pg_dump, daily), so its restore test runs weekly with the rest.

## Edge cases

- **The console is down, so no change request can be made.** Every step is by hand from git (NFR-2); the runbook never needs the console.
- **Lost secrets.** The runbook lists where each credential the console needs lives (Kamal secrets, the GitHub App key, OPNsense's API key) without any values, and how to rotate one that may have been exposed.
- **A backup older than the last change requests.** Runs and requests after the backup are lost; their pull requests are still in GitHub, so the runbook says how to check open pull requests against the restored database.
- **State drift.** If the VM was replaced by hand, the next plan must show no changes to it; the runbook ends with that check.
- **The worker's in-flight builds.** Partial images under `storage/images` on the old VM are gone; the next weekly build starts fresh.

## Test notes

- The rehearsal in the issue: build a scratch VM from the runbook, restore last night's backup into it, and record the time and any step that needed fixing.
