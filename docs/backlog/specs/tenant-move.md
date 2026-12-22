# TENANT-MOVE: move a VM into another tenant across Terraform states

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-S.1, FR-S.2, FR-6.5, NFR-1. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), point 5 (owner, 2026-12-13). It replaces ACCESS-SEGMENTS part 3's in-place "Move to tenant". Blocked by VM-ONE-SHAPE (point 9): every VM, the moved one included, is in one module shape, so a move writes that shape. The owner's answers of 2026-12-13 are recorded below where they apply.

Mockups (`docs/mockups/console/`, with `instance-page.css`, `projects.css` and `tenants.css`):

- `instance-move.html`: the Settings tab's Move section. It shows the target select, what changes, which files move, that the DNS name is unchanged, the warnings and the refusals.
- `instance-move-run.html`: the move's change page while it runs. It shows each step's state, a failed step 4 with its Resume, the held roots, Revert and Abandon, and the page's other states.

`instance-v2-settings.html`'s "Move to tenant" section now links to the new section.

## Scope

### First, a spike in a test root

Before any console code, prove these in `tf-config/test-moves/`, with two roots and two throwaway VMs, as `tf-config/test-tenants/` did:

- **One apply imports and updates.** `terraform apply` of a saved plan imports a VM (`/ha-datacenter/vm/<name>`) and its record through `import` blocks and updates the VM's `network_interface` in place.
- **A failed update keeps the import.** When that in-place update fails (for example, the target port group is removed before the apply), the imports stay in state. Record what `terraform state list` shows.
- **A module-wide removed block only forgets.** `removed { from = module.x  lifecycle { destroy = false } }` plans only `forget`.
- **The target plan is narrow.** After the import, the target plan shows only `network_interface` on the VM and `content` and `allow_overwrite` on the record, in the one VM shape (VM-ONE-SHAPE).
- **What VM-ONE-SHAPE's spike step 7 already found** (#239, 2026-12-14, importing a created VM into a second root in the one shape, without `ovf_path`):
  - with `disk_label = "Hard disk 1"` the VM imports with no change; with `"disk0"` its plan removes the disk and adds a new one, which the disk check refuses. So every moved VM's file has `"Hard disk 1"`, a created one's included: confirmed.
  - the record's import plans an in-place update of `content` and `allow_overwrite`, writing the same value (the address it already has), because the import doesn't read those two back. **The move's plan check must allow exactly that**: an update of the record limited to `content` (the new address, the same one, or unknown) and `allow_overwrite`.
- **Both kinds of VM move cleanly.** A VM the console created (`disk_label = "disk0"`, an `ovf_path` in its source file) and an imported one (`"Hard disk 1"`) each import into the target at `vsphere_virtual_machine.this` and `cloudflare_record.this[0]`, written without `ovf_path` and with `disk_label = "Hard disk 1"`: the import labels the disk as vSphere does, so a created VM's `"disk0"` doesn't carry over (confirmed by VM-ONE-SHAPE's spike step 7, #239). There's no disk or VM replacement. VM-ONE-SHAPE's spike step 7 starts this.
- **A disk grow after the move.** Resize's plan on the moved VM grows `disk[0].size` in place.
- **The abandon command.** `terraform state rm` of the import addresses after a failed first apply leaves the target state as it was before.

Record the plans in the issue.

### The change

**`MoveRequest`** takes an instance and a target tenant. It's offered on the instance's Settings tab and confirmed by typing the VM's name (`ConfirmsName`).

- **The target select** lists the ready new tenants other than the VM's own, each with its posture, /28 and addresses left. A full or not-ready tenant is shown disabled with its state. Legacy tenants never appear.
- **The in-place move's code goes:** the same-root write in `MoveRequest#submit!` and `Runs::ApplyJob#finish_move`'s single-root path.
- **What stays:** `Generated::InstanceFile::TENANT`, the placement output `tenant_network_id` and `Runs::TerraformPlan::NETWORK_REFERENCE`. `VmRequest` writes every requested VM with them, and the moved VM's target file uses them too.

**Refusals** (`MoveRequest#refusal`). Each is checked at proposal and again at approval, and the root checks run once more at merge. Each shows in place of the button:

| Reason | Words |
|---|---|
| The target isn't ready, is full, is its own tenant, or is legacy | "web-1 can't move into fleet: its tenant is creating" (or full, or already its tenant) |
| The VM isn't created yet, or is powered off | "web-1 isn't created yet: it moves once main is applied." / "web-1 is powered off: start it first, since the move waits for its new address." |
| A change is open on the source, the target or the network root, or one of them is held | "Change #52 is open on the network project: finish it first." / "tenant shadetree (Legacy) is held by move #49: resume or finish it first." |
| A tidy change is pending for this name | "The tidy change of move #49 (#50) is still open: apply it first." |
| The console's own VM | "console runs the console's worker, which a move would cut off mid-run: the owner moves it by hand with the runbook, with the same files and steps." |
| A hand-written instance file | as in ACCESS-SEGMENTS |
| A static address | "web-1's guest tools report a static address: it wouldn't take one from fleet's DHCP." |
| Owns persistent volumes | "web-1 owns volumes, which don't move with it yet." |
| Grants the target's posture refuses | as in ACCESS-SEGMENTS' `access_refusal`, against the target's posture |
| The instance source of grants on other VMs | as in ACCESS-SEGMENTS' `access_refusal` |

**Warnings** (shown, not refused):

- grants from its current tenant on other VMs, which no longer cover it;
- egress its current tenant loses (`RetireRequest.egress_words`);
- **egress the target's VMs gain:** each egress of the VM that the target doesn't already hold becomes a rule for the whole target tenant (a warning, not a refusal: owner, 2026-12-13);
- VMs that reached it without crossing OPNsense (`MoveRequest#same_network`).

**What the change writes.** It's a `ChangeRequest` of kind `move`, with `root` the target and `source_root` the source, in one commit:

| Root | File | Content |
|---|---|---|
| target `tf-config/tenants/<t>/` | `instance_<vm>.tf` | the one VM shape (VM-ONE-SHAPE) from the VM's last values: the same name, size, `guest_id`, `dns_zone`, `dns_name` and `fleet_agent`, with `network = "tenant"`. No `ovf_path`, `guestinfo` or cloud-init module: the VM is imported, not created. `disk_label = "Hard disk 1"` for every VM, the label the import writes (confirmed by VM-ONE-SHAPE's spike step 7, #239). |
| target | `import_<vm>.tf` | `import { to = module.<vm>.vsphere_virtual_machine.this, id = "/ha-datacenter/vm/<vm>" }` and `import { to = module.<vm>.cloudflare_record.this[0], id = "<zone id>/<record id>" }`. The record's IDs are read from the source state (`terraform show -json` in a `plan` run) at `module.<vm>.cloudflare_record.this[0]` when the change is proposed. A source state that still has VM-ONE-SHAPE's old addresses (not yet applied) is refused: "Apply <root> once to record VM-ONE-SHAPE's moves first." |
| target | `instance_<vm>.services.yml` | moved from the source root, unchanged |
| source | `instance_<vm>.tf`, `instance_<vm>.services.yml` | deleted |
| source | `removed_<vm>.tf` | `removed { from = module.<vm>  lifecycle { destroy = false } }` |
| `tf-config/projects/network/` | `access_<vm>.tf` | written again for the target tenant, as `AccessRequest.follow_move!` writes it: its egress becomes the target's, leaving out egress another target VM holds (`held_elsewhere?`) |

**Plans and approval.** The propose run plans the target, source and network roots in that order. Each runs in its own directory with only its own credentials:

- the target and source get the vSphere VM account, the Cloudflare token and the state key;
- the network root gets the OPNsense key and the state key.

`Runs::CombinedPlan` gives one summary and one fingerprint. `Runs::TerraformPlan` gains a move check that refuses anything but:

- **target:** importing exactly those two addresses with those IDs; an update of `module.<vm>.vsphere_virtual_machine.this` whose changed attributes are within `network_interface` (or no update, for a VM already on the target's port group); and an update of `module.<vm>.cloudflare_record.this[0]` whose changed attributes are within `content` (its new address, the same one, or unknown) and `allow_overwrite`, which the import doesn't read back (VM-ONE-SHAPE's spike step 7);
- **source:** `forget` of addresses under `module.<vm>`;
- **network:** for each egress of the VM, the rules this move adds or removes, and nothing else:
  - a create on the target's interface only for egress no other target VM holds;
  - a delete on the source's interface only for egress no other source VM holds (`AccessRequest#tenant_egress`, on both tenants);
  - nothing on interfaces, aliases, Kea or another tenant's objects.

### Holds

The owner accepted on 2026-12-13 that a move holds the target, source and network roots, so one move runs at a time and access changes wait.

- **A `root_holds` table:** `root` (a root path, unique), `change_request_id`, `held_at`. The network project has no `tenants` row, so holds can't live on that table. A table keyed by root path covers tenant and system roots alike, and its unique index makes a second hold fail in the database.
- **Taken at merge** for the target, the source and the network roots, in the merge's transaction, after the refusals are checked once more. They aren't taken at proposal, so a waiting review blocks nothing. They're released when step 5 commits, or when a Revert is applied.
- **While a root is held:**
  - `ApplyJob` refuses any other change on it, naming the holder;
  - `ChangeRequest.propose!` refuses any change whose root is held;
  - refresh plans still run;
  - `Runs::InstanceSync` neither marks the VM removed from the source nor creates it in the target until step 5 moves the row.
- **Holds survive worker restarts.** `Runs::RecoverInterruptedRunsJob` fails the interrupted run with its step, and the holds stay until the move is resumed or reverted.

### The run

On approval and merge, `Runs::ApplyJob` sees `kind == "move"` and runs `Runs::Move`. After each step it records `move_step` on the change, and each step's apply takes `TerraformLock` in the order source, target, network.

The owner listed import, `removed`, switch and files as four steps. Import and switch are one apply here: a separate `terraform import` would write state outside a reviewed plan (ADR 0001), while the target's approved plan covers both (FR-S.2). The owner approved this order on 2026-12-13. The steps:

1. **`target_applied`.** Re-plan the three roots from main and compare the fingerprint with the approved one. Apply the target's saved plan: the two imports and the card's move to the target port group.
2. **`forgotten`.** Apply the source's saved plan, which only forgets `module.<vm>`.
3. **`network_applied`.** Apply the network's saved plan, which moves the VM's egress rules. It runs before the restart, so the target's rules exist before the VM has an address there.
4. **`addressed`, `dns`.**
   - Restart the guest (`guest.reboot`, as today's `finish_move`), unless its guest already reports an address in the target's /28 (a VM of a mapped ADR 0021 tenant, already on its port group: see TENANT-RENAME).
   - Wait up to 15 minutes for a guest address inside the target's /28.
   - Run a plan targeted at the record, under the target's lock, as today's `dns`, and apply it.
5. **`done`.** In one transaction:
   - move the instance row (its `disk_label` and `guest_grows_disk` with it), `instance_services`, `backup_checks`, `service_checks` and `size_samples` for `<vm>` to the target tenant;
   - delete the three holds;
   - mark the change applied.
6. **Tidy.** Propose a change deleting `import_<vm>.tf` and `removed_<vm>.tf`. Both roots must plan no changes. The owner approves it without a second factor (owner, 2026-12-13): `ChangeRequest#approve!` skips the code for `kind: tidy` only, and refuses the approval if either plan isn't "No changes". Until it's applied, `RetireRequest` and `ResizeRequest` refuse the VM ("its move's tidy change (#64) is still open: apply it first"). Requests or moves of that name into either root are refused too.

**A VM running Docker** (every Kamal app's VM) moves only because nothing takes a Docker bridge's address for the VM's (VM-GUEST-ADDRESS, 2026-12-16): its guest tools report its bridges too, and just after the card moves the provider's `default_ip_address` can be one (moving shadetree read Kamal's `172.18.0.1`, and step 1's apply failed on the record). `modules/vm` gives the record and its `ipv4` output the first address that can be the VM's own, never one in 172.16.0.0/12 (Docker's default pools), link-local or loopback, and refuses the plan when there's none; step 4's address wait (`VsphereGuestinfo#ipv4`) and the instance's address in the console (`Runs::TerraformPlan`) skip them the same way (`GuestAddress`). No homelab network may use 172.16.0.0/12.

The run logs what may hold the old address (`MoveRequest::HOLDERS`) and when OPNsense's host alias will have followed the record.

**Resize after a move.** A moved VM is in the one shape, so Resize grows its disk like any VM's (owner, 2026-12-13): there's no refusal for moved or imported VMs. `guest_grows_disk` moves with the instance row, so the form still says whether its guest grows the filesystem by itself.

### Failure, resume, revert and abandon

- **A failed run** leaves the change `failed` and merged, with `move_step` and the reason.
- **Resume** (needs a second factor, like Plan again) starts an `apply` run. It takes the locks and continues from the first step not done:
  - step 1: re-plan the target (what's left of the import, plus the card) and apply;
  - step 2: re-plan and apply forget-only;
  - step 3: re-apply the network plan;
  - step 4: wait again for the address, then the record;
  - step 5: the transaction.

  Each remaining plan must pass the move check. If main changed a held root (a hand merge), resume refuses and names the commit.
- **Revert** is offered only after a failed step 1 whose target state holds nothing under `module.<vm>`. The worker checks with `terraform state list` under the target lock. Revert proposes a change restoring the target, source and access files as they were before the move. All three plans must show no changes, and its apply deletes the holds.
- **Abandon** (approved by the owner on 2026-12-13 as a console run; the one exception to ADR 0001).
  - **When it's offered:** after a failed step 1 that imported something, while vSphere still shows the card on the source port group. It's also the way out when the post-import plan keeps failing the move check.
  - **Who:** the owner starts it from the change page, with a second factor, confirmed by typing the VM's name.
  - **What it does:** an `abandon` worker run (a new job type, ADR 0003) runs `terraform state rm` of exactly the addresses in the merged `import_<vm>.tf` that the target state holds, under the target lock, and nothing else. It logs `terraform state list` before and after, and audits the addresses. Then Revert is offered.
- **Before the merge,** a waiting move is closed like any change, and its pull request is closed (`pull_close`).
- **After step 2,** only Resume. The change page says how to put a VM back by hand: in vSphere, set the card back and restart; the target root's next plan will then want the card back. If its old tenant is a new tenant, it can also move back with a new move.

## Edge cases

- **Moving between two new tenants:** the same steps. The source's rules for the VM's egress sit on the source tenant's interface.
- **The record's ID changes** only if someone recreates the record by hand between proposal and run. Step 1's plan then fails the move check (import of a missing ID). Abandon if anything was imported, then Revert, then propose again.
- **fleet-cmdb:** the host is kept, since the name is the same. Its address updates when the agent next reports. It's listed among the holders.
- **One move at a time:** every move holds the network project, so a second move waits.
- **A VM of a mapped ADR 0021 tenant** (TENANT-RENAME): its file is in `tf-config/projects/<p>/` on tenant `<p>`'s port group, and it moves into tenant `<p>`. Step 1 imports with no card update, step 3's network plan is empty (its egress is already tenant `<p>`'s), and step 4 skips the restart since its address is already in the /28. The target-is-its-own-tenant refusal compares tenants (`legacy/<p>` and `<p>`), not port groups.

## Test notes

- Unit specs for the move check, over recorded plan JSON from the spike:
  - each allowed shape passes;
  - each forbidden one is refused with its words: a replace, a destroy, another address, a second VM, or a network rule for egress already held.
- `Runs::Move` specs with stubbed Terraform and vSphere:
  - each step's failure and each resume;
  - Revert's state-list check and Abandon's exact addresses;
  - the holds and the lock order;
  - recovery after a worker restart.
- A system spec of the Settings tab's states: offered with warnings, refused, and in progress (linking to the change).
- On the homelab: move a throwaway VM from a legacy tenant into a scratch tenant, then into a second one. Record each step's log, and that its vSphere UUID and DNS name didn't change.

## As built

Where this spec and ADR 0023 were silent, the pull request decided as follows. Each is open to the owner's review.

- **Step 4 has three records:** `restarted`, `addressed`, `dns` (the `move_step` values are `target_applied`, `forgotten`, `network_applied`, `restarted`, `addressed`, `dns`, `done`). A resume after the restart waits again without restarting the guest a second time; one after a failure at step 3 restarts it. A guest that already reports an address in the target's /28 is never restarted.
- **Revert or Abandon** is decided by what the worker last found in the target's state under `module.<vm>` (`change_requests.move_target_state`, managed resources only, data sources left out): read with `terraform state list` under the target's lock when step 1 fails, by every abandon run, and by a revert's propose run. Empty offers Revert; anything else, or not read, offers Abandon, which reads it again before removing anything.
- **Revert is a change kind of its own** (`revert`, with `move_change_request_id`). The move keeps what it puts back (`move_restore`: the source file's values and the access file's state before the move). Its propose run checks the target's state again and refuses if it holds the VM. Applied, it lifts the holds and supersedes the move, which its page shows as Reverted.
- **The tidy change** is kind `tidy`. Its plans must show no changes at proposal; approval without a code checks that each root's summary is "No changes.". If opening it fails when the move ends, the move's page offers it again.
- **Second factors:** Resume asks for a fresh code (`resume_move`), Abandon a fresh code (`abandon_move`) and the VM's name typed. Revert opens a change, which is approved with a code like any.
- **The record's import ID** is read with `terraform state pull` (the state bucket's key alone, no provider credential), in a scratch copy of the checkout, under the source's lock. The services file's bytes are copied from main, checked intact, and kept on the change. A services file edited by hand refuses the move, since the console can't delete it.
- **Holds beyond the move's own pages:** `ChangeRequest.propose!` raises `ChangeRequest::Held` for a held root (forms say why through `RequestLock.hold`), and Retire, Resize, Access and Services refuse in place of their buttons. A pending move or revert counts as open on the network project, so a second move waits for the first's review too.
- **"A VM name already used in the target"** is any instance row of that name in the target (current or removed, since rows are unique by tenant and name) or a pending change of its file there.
- **Volumes** aren't built yet (ADR 0017), so "owns volumes" is any VM whose state holds more than one disk.
- **A resume after a hand merge** is refused when `git log <merge>..HEAD` names any of the three roots' folders (the resume clones main in full).
- **Abandon** removes only addresses that main's `import_<vm>.tf` names, when that file is the console's (header intact) and names exactly the move's two addresses.
- **Instance and services sync** leave a moving VM's rows alone in both roots until step 5, which moves them (the target's services row, a mirror of main, is replaced). After a move's run ends, both roots are planned again.
- **Approval** checks the move's refusals again, leaving out the move's own open change and its own place in the target's count.
- **Pages:** the Settings tab picks the first tenant that can take the VM, and the select opens the Move dialog again for another (`?move_target=`; [SETTINGS-TAB](settings-tab.md)); a legacy tenant's Move VMs out opens once any new tenant is ready with its root written; a tenant's Activity lists moves out of it; the bell's item for a stopped move says Resume.
- **The spike** (`tf-config/test-moves/`, [runbook](../../runbooks/tenant-move-spike.md)) is the owner's to run on the homelab before the first real move. The move check's spec fixtures take the shapes VM-ONE-SHAPE's spike step 7 recorded (#239) until it does.
- **Removed:** the in-place move (`MoveRequest`'s same-root write, `Runs::ApplyJob#finish_move` and `access_follows`, `AccessRequest.follow_move!`, `Runs::ProposeJob#refuse_lookup_gone!`, `MoveRequest#lookup_kept?`). Kept: `Generated::InstanceFile::TENANT`, the placement output `tenant_network_id` and `Runs::TerraformPlan::NETWORK_REFERENCE`.
- **Review of #248:**
  - The holds go at merge only when nothing can have merged (a refusal before GitHub's merge was asked for, or GitHub saying the head moved); on a lost answer they stay, and Plan again releases them if GitHub says it wasn't merged.
  - The source's first plan must forget exactly the VM and its record; after step 2, the source's state is listed (state key alone, never logged) and the step fails if either is still there.
  - A revert's applied state, its move's holds and the move's `superseded` commit together.
  - Resume is refused while the move's revert is open; the move's page shows it.
  - Abandon refuses when the target's state already has the card on the tenant's port group (Resume finishes the move), needs only GitHub's token and the state key, and logs only the VM's own addresses.
  - The network check refuses a rule whose interface isn't known and any change beyond its interface and source; step 4's record plan may change `content` alone.
  - Retire and Resize also refuse while a done move of that name has no tidy change open or applied.
