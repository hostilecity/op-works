# CONSOLE-MOVE: the owner moves the console's instance into its tenant

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.7). Decisions: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) section 4 and [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md) point 5 (owner, 2026-12-12 and 2026-12-13): the console's own VM moves by hand, with a runbook.

**Owner-run.** No code is written for this issue. The owner follows [`docs/runbooks/move-console-to-tenant.md`](../../runbooks/move-console-to-tenant.md) from a laptop, with `tf-config/bin/tf`. CONSOLE-MOVE-RUNBOOK (#242, pull request #249) wrote and dry-ran that runbook. Closing #242 didn't move the console: on main (2026-12-21), `tf-config/projects/platform/instance_console.tf` still places it on the legacy protected /24.

## Scope

The runbook's steps, in its order:

- **Before (console up).** Create the target tenant. Add its outbound rules on the tenant's Access tab and apply them (step 1). Add the tenant to `tenant_management` beside `legacy_protected` and apply the network project (step 3). Back up both states (step 4). Write the files with the console's generator and open the pull request (step 5).
- **Move (console down, about 15 to 20 minutes).** Stop the worker, merge, and save and read the three plans. Apply the target root, the source root and the network project, in that order. Then restart the VM, check its address and Docker, and apply its DNS record (steps 6 to 9).
- **Records, then checks.** `bin/rails tenants:move_records`, then start the worker (step 10). Check the worker's reach and the integrations (step 11). Update what still holds the old address: `DEPLOY_HOST`, `IMAGE_BUILD_HTTP` with a Kea reservation, and `console_vm` in `console/config/console.yml`, then run an image build (step 12). Apply the tidy change (step 13).
- **Record it.** Each step's check output goes in the issue (no secrets, no tokens), along with anything in the runbook that needed fixing. Runbook fixes go in a pull request.

### `tenant_management`

The runbook's step 3 **adds** the console's tenant to `tenant_management` and **keeps** `legacy_protected`: the deploy runner, and the owner through it, still reach tenants from the legacy protected /24. Removing `legacy_protected` is a separate step. It can happen only once lb, the runner and image builds have left that /24, so it belongs to LEGACY-TENANT-MOVES, not to this issue. This issue is done once the console has left the /24, even though `tenant_management` still lists it.

## Edge cases

- **lb must still be on the legacy protected /24** when the move starts (the runbook's "What must be true"). lb's tunnel reaches the console through that /24's allow-all rule. If lb leaves first, the console needs an inbound rule from lb's new place, and the runbook doesn't cover that. So lb moves after this issue (LEGACY-TENANT-MOVES).
- **The legacy protected /24's "allow LAN to any" rule** is what lets lb, the runner and build VMs reach the console after the move. If FIREWALL-CLEANUP removes it first, the runbook's "Inbound: nothing to add" no longer holds.
- **Rollback** follows the runbook's stopping points A to E. Abandoning a half-import is the owner's hand `terraform state rm` of exactly the import addresses, which the console can't run on itself.

## Open questions for the owner

1. **The tenant's name.** The runbook calls it `platform` and allows any other name.
2. **Its posture.** The runbook advises protected (its "The tenant's posture: protected"). Confirm it, or choose another and revise step 1's outbound list.
3. **Order against FIREWALL-CLEANUP (#277).** Move the console before the hand-made rule cleanup, or keep the legacy protected /24's allow-all rule until lb, the runner and image builds have moved too.
4. **The window.** When to take the console down. The runbook estimates about two hours of work, with 15 to 20 minutes down.
