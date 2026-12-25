# OPS-CONSOLE-RECOVERY: rebuild the console VM from git and the Backup bucket

Implementation details for the GitHub issue with this key. Requirements: NFR-2. Answers OQ-4's recovery part (owner, 2026-12-08): a runbook from git plus a restore from the Backup bucket.

Blocked by P5-ACCEPT, which turns on the console's own backup and proves it restores onto a scratch VM. The backup is switched on through Change services on `console` (adding `backup_agent` to `instance_console.services.yml`); pg_dump daily is our suggestion, not the owner's choice.

**Status (2026-12-23):** the runbook is written and nobody has tried it: the rehearsal is left. It differs from the steps below in three places. It forgets a lost instance with `state rm`, not a `removed` block, so its address stays the same. It takes `ovf_path` out again before the file goes to main, since the image is on the laptop. It moves the change numbers past the branches on GitHub before the console starts. It also covers losing only the database. It gives no deploy from the laptop.

**After the console's move (2026-12-24):** the runbook is for tenant `op-works`. The new instance gets a static MAC address, so that its address can be reserved before it starts.

## Scope

`docs/runbooks/console-recovery.md`, for the owner at a workstation with the repository, Terraform, Packer, Ansible, the state bucket's credentials, the Kamal secrets and the age identity for backups. The steps, in this order:

1. **Confirm and stop.** The console VM is really gone or unusable, and nothing holds the state lock.
2. **Build an image.** The console's images live on its own worker volume, so they are lost with it. Build an OVA from the workstation with `images/build.sh`.
3. **Recreate the VM.** `instance_console.tf` calls `modules/vm` without an `ovf_path` (imported without its OVF in #102, in the one VM shape since VM-ONE-SHAPE), so it can't deploy an OS. Rewrite it onto `modules/vm` with the new OVA, cloud-init and the fleet agent setting, forget the old address with a `removed` block, and apply with `-target=module.console`. The new VM stays protected (FR-1.2).
4. **Ansible.** `ansible-playbook -i inventory.py playbook.yml --limit console` with `CONSOLE_DB_PASSWORD` set: Docker, PostgreSQL and the `kamal` network (`172.30.9.0/24`), as in `console/README.md`, Deploy.
5. **Restore before deploying.** Restore `console_production` from the newest backup into the empty server, by the hand-restore steps in `console-setup.md` ("Restoring by hand"), into that database name. The cache, queue and cable databases aren't restored; the deploy's `db:prepare` recreates them. Restoring first keeps `db:prepare` from creating an empty schema and the worker from starting recurring jobs against it.
6. **Deploy.** Re-run the Deploy workflow on main with "skip pause" (its runner is on lb), or Kamal from the workstation with the same secrets. `CREDENTIALS_PRIVATE_KEY` must be the same key as before, or the restored integrations' sealed credentials can't be opened.
7. **Check.** `/health`, the worker's heartbeat, no run left "running", a dry-run plan, and a plan showing no changes to the console VM.

## Edge cases

- **The console is down, so no change request can be made.** Every step is by hand from git (NFR-2); the runbook never needs the console.
- **Lost secrets.** The runbook lists where each credential lives (the Kamal secrets, the GitHub App key, OPNsense's API key), without values, and how to rotate one that may have been exposed. A lost `CREDENTIALS_PRIVATE_KEY` means re-entering every integration's credentials.
- **A backup older than the last change requests.** Requests and runs after the backup are lost; their pull requests are still in GitHub, and the runbook says how to compare open pull requests with the restored database.
- **Partial images** on the old worker volume are gone; the next weekly build starts fresh.

## Test notes

- The rehearsal in the issue: build a scratch VM by the runbook, restore last night's backup into it, and record the time and each step that needed fixing.
