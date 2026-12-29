# FLEET-AGENT-VAR-CLEANUP: rewrite the instance files that still set fleet_agent, then drop modules/vm's fleet_agent variable

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Follows [FLEET-AGENT-SERVICE](fleet-agent-service.md); backlogged at the owner's decision of 2026-12-17.

## Why

Since FLEET-AGENT-SERVICE, whether a VM has the fleet agent is whether its services file lists `fleet_agent`, and the console no longer writes or reads `fleet_agent` in an instance file. `tf-config/modules/vm`'s `fleet_agent` variable was kept, unused, only so the instance files written before still validate and render byte for byte (their checksums are the console's).

## What it needs

1. **Rewrite the instance files through the console**, never by hand, so each checksum stays the console's (FR-2.4, ADR 0004). On main when this was backlogged, these set it:
   - `tf-config/projects/fleet/instance_fleet.tf` and `instance_sandbox.tf`
   - `tf-config/projects/homealert/instance_security.tf`
   - `tf-config/projects/platform/instance_console.tf` and `instance_lb.tf`
   - `tf-config/tenants/shadetree/instance_shadetree.tf` and `instance_stg-shadetree.tf`

   Check again with `git grep -n "fleet_agent *=" tf-config` first: a move or a resize may have rewritten some already. Each rewrite must plan with no change to the VM.
2. **Then drop the variable** from `tf-config/modules/vm/variables.tf`, once no file sets it. `spike.tf` (the phase-0 spike) stopped setting it in FLEET-AGENT-SERVICE.
3. Update the "As built" note in [`fleet-agent-service.md`](fleet-agent-service.md) that says the variable stays.

## Not in scope

The services files and the agents on those VMs: nothing changes there.

## As built

**No console path rewrote these files.** Each plan reads `fleet_agent = true|false` back into the instance's recorded values (`Runs::TerraformPlan#declared`), and Resize and Move render from those values, so both keep the line, and there is no "regenerate" button. So this issue follows VM-DNS-ZONE's and VM-ONE-SHAPE's conversions.

**First pull request: a rake task,** `bin/rails vms:drop_fleet_agent` (`Generated::FleetAgentConversion`), run on a checkout like `vms:convert_one_shape`, in two runs:

- **The rewrite** (`ROOT=<checkout>`) only writes files in the checkout; it changes nothing in the database, so a rewrite pull request that never merges leaves nothing behind.
  - It renders each current instance file in a VM root that still sets `fleet_agent` again, with the console's generator, from the instance's last values without the line, and writes it through `Generated::Writer` (atomic, its checksum and folder checks). So each checksum stays the console's.
  - Only the `fleet_agent` line, the alignment of the other arguments (it was the longest name, and the generator aligns as `terraform fmt` does) and the checksum change. A file still carrying the older second header line ("Change the instance through the console instead.") gets the current one too.
- **The clean** (`ROOT=<checkout of the new main> CLEAN_VALUES=1`, after the rewrite is merged) takes `fleet_agent` out of the values a later Resize or Move renders from, so neither writes the line back: each such instance's recorded file values (`Instance#file_values`) and its last merged change (what `ChangeRequest.last_generated_values` reads). Every other change record (older merged ones, rejected, superseded) keeps its history. It refuses while any file in the checkout still sets `fleet_agent`, and for an instance whose file isn't the console's from its values without it.
- Both refuse, and write nothing:
  - while a change of an instance file (request, resize, retire, move) is open, or failed after its merge;
  - a symlinked ROOT, a symlinked file, or a file whose real path is outside ROOT's;
  - a file with no recorded values;
  - a file that isn't exactly the console's from its values and its own `fleet_agent` line;
  - a file in a form from before VM-DNS-ZONE or VM-ONE-SHAPE.

  Every check runs before anything is written. A refusal from `Generated::Writer` itself (a name another file of the root declares) can come after earlier files were written: start again from a fresh checkout.
- Both are idempotent. `modules/vm` has ignored the variable since FLEET-AGENT-SERVICE, so every root plans no change.

**The owner's steps,** once that pull request is merged and the console deployed. They follow the console move runbook (`docs/runbooks/move-console-to-tenant.md`, step 5), with `C` and `WEB` set as it sets them:

1. **Refresh** on Instances, so each instance's values are recorded from main. Finish or close any open request, resize, retire or move.
2. **Main's `tf-config` into the web container** as a scratch repository:
   ```sh
   git fetch origin
   git archive origin/main tf-config | ssh "$C" "docker exec -i $WEB sh -c 'rm -rf /tmp/fleet-var && mkdir /tmp/fleet-var && tar -C /tmp/fleet-var -xf - && cd /tmp/fleet-var && git init -q && git add -A && git -c user.name=fleet-var -c user.email=fleet-var@localhost commit -qm main'"
   ```
3. **Rewrite** (files only):
   ```sh
   ssh "$C" "docker exec -e ROOT=/tmp/fleet-var $WEB bin/rails vms:drop_fleet_agent"
   ```
   It prints `Wrote tf-config/.../instance_<name>.tf.` for each of the seven (fleet, sandbox, security, console, lb, shadetree, stg-shadetree), wherever each now lives. `Refused: ...` means it stopped: fix what it says, then repeat steps 2 and 3.
4. **Bring the files back** on a new branch:
   ```sh
   ssh "$C" "docker exec $WEB sh -c 'cd /tmp/fleet-var && git add -A && git diff --cached --binary'" > fleet-var.patch
   git switch -c fleet-agent-var-rewrite origin/main
   git apply --index fleet-var.patch
   ```
   `git diff --cached -w` must show, in each of the seven files, only:
   - the checksum line;
   - the removed `fleet_agent = …` line;
   - for a file that had the older second header line, that line replaced by the current one ("Change it through the console instead.").

   `git grep -n "fleet_agent *=" tf-config` then finds only a comment in `projects/network/networks.auto.tfvars` and `modules/tenant`'s test rule map.
5. **Plan each root by hand** on that branch:
   - `tf-config/bin/tf fleet plan`
   - `tf-config/bin/tf homealert plan`
   - `tf-config/bin/tf platform plan`, or `tenants/platform` if the console has moved
   - `tf-config/bin/tf tenants/shadetree plan`

   Each must say "No changes".
6. **Commit, push and open a pull request,** and merge it by hand once Infra CI passes. It applies nothing: a no-change plan needs no apply.
7. **Clean the recorded values,** after the merge: repeat step 2 (main's `tf-config` now without the line), then
   ```sh
   ssh "$C" "docker exec -e ROOT=/tmp/fleet-var -e CLEAN_VALUES=1 $WEB bin/rails vms:drop_fleet_agent"
   ```
   It prints `Took fleet_agent out of N instances' recorded values and M recorded changes.`, or `Nothing to do.`, and writes no file. A refusal naming a file means main isn't what the console would generate for it: Refresh, then repeat this step.

**Second pull request: the variable,** opened as a draft from main at the same time. It drops `variable "fleet_agent"` from `tf-config/modules/vm/variables.tf` and updates FLEET-AGENT-SERVICE's "As built". Infra CI's `terraform validate` of every root is its guard: it fails on the unknown argument while any instance file still sets `fleet_agent`, so the draft goes green only once the rewrite above is on main (update its branch from main, then mark it ready).

## As built: the variable

`variable "fleet_agent"` is gone from `tf-config/modules/vm/variables.tf`, and FLEET-AGENT-SERVICE's "As built" says so. This change merges only once the seven rewritten files are on main. Until then, Infra CI's `terraform validate` of every root fails on the unknown argument, which is its guard.
