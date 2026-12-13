# TENANT-MOVE: move a VM into another tenant across Terraform states

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-S.1, FR-S.2, FR-6.5, NFR-1. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), point 5 (owner, 2026-12-13). This replaces ACCESS-SEGMENTS part 3's in-place "Move to tenant".

Mockups (`docs/mockups/console/`, with `instance-page.css` and `projects.css`):

- `instance-move.html`: the Settings tab's Move section. It shows the target select, what changes, which files move, the DNS name unchanged, the warnings and the refusals.
- `instance-move-run.html`: the move's change page while it runs. It shows each step's state, a failed step 3 with its Resume, and the held roots.

`instance-v2-settings.html`'s "Move to tenant" section is replaced by a link to the new section.

## Scope

### First, a spike in a test root

Before any console code, prove in `tf-config/test-moves/` (two roots, two throwaway VMs, as `tf-config/test-tenants/` did):

- `terraform import` of a VM (`/ha-datacenter/vm/<name>`) and its record into a root whose configuration also has an `import` block for the same address, after which that block plans as a no-op;
- a module-wide `removed { from = module.x  lifecycle { destroy = false } }` plans only `forget`;
- the target plan after import shows only `network_interface` on the VM and `content` on the record, with `modules/vm/imported`;
- a VM requested with `modules/vm` (OVF, cloud-init) moves this way with no disk or VM replacement.

Record the plans in the issue. If the import beside its block is refused, the worker imports with a plan of `import_<vm>.tf` alone (ADR 0023's consequence), and the spec is amended.

### The change

**`MoveRequest`** takes an instance and a target tenant. It's offered on the instance's Settings tab, confirmed by typing the VM's name (`ConfirmsName`). The target select lists the ready new tenants other than the VM's own, each with its posture, /28 and addresses left. Full tenants are disabled with "full", and legacy tenants never appear.

**Refusals** (`MoveRequest#refusal`), each shown in place of the button:

| Reason | Words |
|---|---|
| target not ready, full, own, or legacy | "web-1 can't move into fleet: its tenant is creating" (or full, or already its tenant) |
| VM not created yet | "web-1 isn't created yet: it moves once main is applied." |
| a change pending on the VM or its access file | "web-1 already has a change waiting (#52): finish it first." |
| either root held by another move | "tenant shadetree (Legacy) is held by move #49: resume or finish it first." |
| a tidy change pending for this name | "The tidy change of move #49 (#50) is still open: apply it first." |
| the console's own VM | "console runs the console's worker, which a move would cut off mid-run: the owner moves it by hand with the runbook (being rewritten for cross-state moves)." |
| hand-written instance file | as ACCESS-SEGMENTS |
| static address | "web-1's guest tools report a static address: it wouldn't take one from fleet's DHCP." |
| owns persistent volumes | "web-1 owns volumes, which don't move with it yet." |
| grants the target posture refuses | as ACCESS-SEGMENTS' `access_refusal`, against the target's posture |
| instance source of grants on other VMs | as ACCESS-SEGMENTS' `access_refusal` |

**Warnings** (shown, not refused):

- grants from its current tenant on other VMs, which no longer cover it;
- egress its current tenant loses (`RetireRequest.egress_words`);
- VMs that reached it without crossing OPNsense (`MoveRequest#same_network`).

**What the change writes** (`ChangeRequest` kind `move`, `root` the target, `source_root` the source; one commit):

| Root | File | Content |
|---|---|---|
| target `tf-config/tenants/<t>/` | `instance_<vm>.tf` | `modules/vm/imported`'s shape from the VM's last values: same name, size, `guest_id`, `dns_zone`, `dns_name` and `fleet_agent`, on the target's port group |
| target | `import_<vm>.tf` | `import { to = module.<vm>.vsphere_virtual_machine.vm, id = "/ha-datacenter/vm/<vm>" }` and `import { to = module.<vm>.cloudflare_record.this, id = "<zone id>/<record id>" }`, the record's IDs read from the source state (`terraform show -json` in a `plan` run) when the change is proposed |
| target | `instance_<vm>.services.yml` | moved from the source root, unchanged |
| source | `instance_<vm>.tf`, `instance_<vm>.services.yml` | deleted |
| source | `removed_<vm>.tf` | `removed { from = module.<vm>  lifecycle { destroy = false } }` |
| `tf-config/projects/network/` | `access_<vm>.tf` | written again for the target tenant (`AccessRequest.follow_move!`'s content): egress from the target's alias on its interface |

The change holds every path it writes in `ChangeRequest`'s pending index, so no other change can open on them.

**Plans and approval.** The propose run plans the target, source and network roots in that order, each in its own directory with only its own credentials:

- **target and source:** the vSphere VM account, the Cloudflare token and the state key;
- **network:** the OPNsense key and the state key.

`Runs::CombinedPlan` gives one summary and one fingerprint. `Runs::TerraformPlan` gains a move check that refuses anything but:

- **target:** importing exactly those two addresses with those IDs; an update of `module.<vm>.vsphere_virtual_machine.vm` whose changed attributes are within `network_interface`; an update of `module.<vm>.cloudflare_record.this` whose changed attribute is `content` (or `content` unknown);
- **source:** `forget` of addresses under `module.<vm>`;
- **network:** creates, updates and deletes of `opnsense_firewall_filter` rules whose description names `<vm>`'s egress; nothing on interfaces, aliases, Kea or another tenant's objects.

### The run

On approval and merge, `Runs::ApplyJob` sees `kind == "move"` and runs `Runs::Move`, which records `move_step` on the change after each step:

0. **Hold.** At merge, `tenants.held_by` is set on both VM roots, in the merge's transaction. A root held by another change refuses the merge.
1. **Import** (`imported`). Take `TerraformLock` on the source, then the target. Re-plan the three roots from main and compare the fingerprint to the approved one (FR-S.2). For each `import` block in the merged `import_<vm>.tf`, run `terraform import <to> <id>` in the target root unless `terraform state list` already has it. Re-plan the target: the move check must pass with no imports left.
2. **Forget** (`forgotten`). Apply the source's saved plan, which must be forget-only.
3. **Switch** (`switched`, `addressed`, `dns`):
   - Apply the target's saved plan, which moves the card.
   - Restart (`guest.reboot`, as today's `finish_move`), and wait up to 15 minutes for a guest address inside the target's /28.
   - Run a plan targeted at the record, under the target's lock, as today's `dns`, and apply it.
4. **Network and records** (`done`).
   - Apply the network's saved plan under its lock.
   - In one transaction, move the instance row, `instance_services`, `backup_checks`, `service_checks`, `size_samples` and open alerts for `<vm>` to the target tenant.
   - Clear `held_by` on both roots, and mark the change applied.
5. **Tidy.** Propose a change deleting `import_<vm>.tf` and `removed_<vm>.tf`. Both roots must plan no changes. It's approved like any change.

The run logs what may hold the old address (`MoveRequest::HOLDERS`) and when OPNsense's host alias will have followed the record.

### Failure and resume

- A failed run leaves the change `failed`, merged, with `move_step` and the reason.
- The change page offers **Resume** (needs a second factor, like Plan again). Resume starts an `apply` run that takes both locks and continues from the first step not done, as ADR 0023's table has it:
  - step 1: import only what's missing;
  - step 2: re-plan and apply forget-only;
  - step 3: skip the apply if vSphere shows the card on the target port group, then wait again for the address, then the record;
  - step 4: re-apply the network plan, then the transaction.
- Each remaining plan must pass the move check. If main changed a held root (a hand merge), resume refuses and names the commit.
- **Revert** (only while `move_step` is empty, since main already has the move's files) proposes a change restoring both roots' files as they were before the move. Both plans must show no changes, and its apply clears the holds. Before the merge, a waiting move is closed like any change, and its pull request closed (`pull_close`).
- No automatic rollback after step 2. The change page says how to put a VM back by hand: in vSphere set the card back, restart, and plan again in the target root, which will show the card's change. If its old tenant is a new tenant, it can also move back with a new move.
- **Holds** survive worker restarts: `Runs::RecoverInterruptedRunsJob` fails the interrupted run with its step, and the holds stay until resumed or closed.
- **While a root is held:**
  - `ApplyJob` refuses any other change on it with the holder named;
  - `ChangeRequest.propose!` refuses any change whose root is held;
  - refresh plans still run, and `Runs::InstanceSync` neither marks the VM removed from the source nor creates it in the target until step 4 moves the row.

## Edge cases

- **Moving between two new tenants:** the same steps. The source's access rules for the VM's egress sit on the source tenant's interface and move to the target's in step 4.
- **The record's ID** changes only if someone recreated it by hand between the proposal and the run. Then step 1's import fails with "record not found", and the change must be closed and proposed again.
- **A VM powered off:** refused at proposal ("start web-1 first: a move needs its new address").
- **fleet-cmdb:** the host is kept (same name). Its address updates when the agent next reports. It's listed among the holders.
- **Two moves at once** on different roots run in parallel. On a shared root, the hold refuses the second.

## Test notes

- Unit specs for the move check over recorded plan JSON from the spike: each allowed shape passes, and each forbidden one (a replace, a destroy, another address, a second VM) is refused with its words.
- `Runs::Move` specs with a stubbed Terraform and vSphere: each step's failure, each resume, the lock order, the holds, and recovery after a worker restart.
- A system spec of the Settings tab's three states: offered with warnings, refused, and in progress (linking to the change).
- On the homelab: move a throwaway VM from a legacy tenant into a scratch tenant, then into a second one. Record each step's log and that its vSphere UUID didn't change.
