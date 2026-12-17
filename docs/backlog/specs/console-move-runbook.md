# CONSOLE-MOVE-RUNBOOK: rewrite the console's move for a cross-state move

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, NFR-2. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), point 5 (owner, 2026-12-13): the console's own VM still moves by hand, and its runbook needs rewriting for a cross-state move. Builds on TENANT-MOVE, whose files and steps it follows by hand.

## Scope

Rewrite `docs/runbooks/move-console-to-tenant.md`, which today describes ADR 0021's in-place move (one root: the instance file changed, an apply, restart, DNS), for ADR 0023's move from `legacy/platform` into a new tenant (`platform` or another, created first from the console):

- **Before.** These stay from today's runbook, reworded for tenants:
  - the egress the worker needs from the target tenant, as the tenant's outbound rules on its Access tab (ACCESS-PORTS), every one explicit for a protected tenant (ADR 0024);
  - the `images` tenant, or a grant to the preseed port;
  - `tenant_management` pointed at the new tenant afterwards.

  Add: the target tenant exists and is ready; no other change or move holds `legacy/platform` or the target root; take backups of both states.
- **The pull request,** made with the console's generator from a shell on the console (`bin/rails tenants:move_files[console,<target>]`, which this item adds: `ConsoleMove` runs MoveRequest's checks and writes its files with the generator a move's propose run uses, into a checkout). It holds the same files as a console move: the target's `instance_console.tf` (the one VM shape, VM-ONE-SHAPE) and `import_console.tf`, its services file, the source's `removed_console.tf`, and `access_console.tf` for the target if the console has one (it has none on main). It's reviewed and merged by hand, not through the console's approval, since the console can't apply it. The console's worker is paused for it (`Deploy pause`), so no run starts on these roots meanwhile.
- **From a machine other than the console**, with `tf-config/bin/tf`, in the console move's order:
  1. apply the target root's plan (it imports the VM and its record, and moves the card);
  2. apply the source root (forget only);
  3. apply the network project;
  4. restart the VM in vSphere, wait for its address on the new /28, then a targeted apply of its record.

  Each step lists its check and what to do if it fails, mirroring ADR 0023's table.
- **After.** Check the worker's reach to ESXi, OPNsense, GitHub, the state bucket, fleet-cmdb's operator API and SMTP. Unpause the worker. Then the console's records: `bin/rails tenants:move_records[console,<target>]` moves the console's instance row and history to the target, as step 5's transaction does (`Instance.move_records!`, shared with `Runs::MoveWork`), before the worker starts again, and proposes the tidy change. Then the tidy change, through the console.
- **Rollback,** at each step. If step 1 imported nothing, revert the pull request. If it imported something and the card is still on the source port group, `terraform state rm` the import addresses, then revert. That's the console's Abandon (approved by the owner on 2026-12-13); for the console's own VM it's a hand step by the owner, since the console can't run it on itself. After step 2, set the card back in vSphere, restart, and reverse with a second pull request, by hand.
- The console's Settings tab refusal links to the rewritten runbook. Its "being rewritten" note goes.

## Test notes

- Dry run the runbook on a throwaway VM standing in for the console, in a test root (TENANT-MOVE's `tf-config/test-moves/`), and record it in the issue.
- The owner reviews the runbook before the real move.
