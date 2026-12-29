# VM-ONE-SHAPE spike: one VM shape for created and imported VMs (#239)

> **Done (2026-12-14), and the kit is gone.** The spike passed; its results are in [#239's comment](https://github.com/hostilecity/op-works/issues/239#issuecomment-7704090461). VM-ONE-SHAPE's pull request removed `tf-config/test-shapes/`: `module/` became `tf-config/modules/vm`, and `today/` called `modules/vm/imported`, which is gone. To run it again, check out #245's merge (`dab18a6`), where the kit is as this runbook describes it.

VM-ONE-SHAPE (#239, [spec](../backlog/specs/vm-one-shape.md), [ADR 0023](../decisions/0023-tenants-own-roots-cross-state-moves.md) point 9) puts every VM in one `modules/vm`, with a per-VM `disk_label`, and lets Terraform grow every VM's disk. Before the console or any instance file changes, this spike proves on the real ESXi host, for a VM created by `modules/vm` and a VM imported the way the seven on main were:

1. a no-change conversion to the one shape, planning only `moved` changes;
2. an in-place disk grow on each, with the same vSphere UUID;
3. CPU and memory changes on each;
4. what a wrong `disk_label` plans;
5. whether the OVA is still checked once `ovf_path` is dropped;
6. which disk label an import into the one shape writes, for TENANT-MOVE.

**Steps 2 and 3, for both VMs, must pass.** If either fails, stop, record it on #239, and tear down. The item then goes back to the owner, and TENANT-MOVE stays blocked. The other steps give the disk check's specs their plan JSON and inform later decisions. They don't block.

It takes about an hour. Nothing outside the kit is touched.

## The kit

Everything is in `tf-config/test-shapes/`:

| Path | What it is |
|---|---|
| `module/` | The candidate `modules/vm`, as the spec writes it. If the spike passes, VM-ONE-SHAPE's pull request copies it over `tf-config/modules/vm` and deletes `modules/vm/imported`. Until then only the roots below call it. |
| `today/` | Stage 1. `shape-created` is deployed from the OVA through today's `modules/vm`. `shape-imported` is deployed by hand, then imported through today's `modules/vm/imported` with an `import` block, as #102 did. |
| `one-shape/` | Stage 2 and on. The same two VMs in `module/`, with `disk_label = "disk0"` and `"Hard disk 1"`. |
| `moved/` | Step 7. `shape-created` imported in the one shape without `ovf_path`, as a TENANT-MOVE target root imports a VM. |
| `forget/` | Step 7. `one-shape/` without shape-created, plus a `removed` block that forgets it, as a TENANT-MOVE source root does. |
| `inspect.sh` | Prints what to record from a state or a saved plan, and keeps the full JSON under `out/`. For a VM update it runs the spec's disk check: only a larger `size` on a disk with the same label is allowed. |

The VMs are `shape-created` and `shape-imported` (the spec calls them `shape-new` and `shape-old`), with records `shape-created-vm` and `shape-imported-vm` in hostilecity.net, on Protected Network. No existing VM, record or root is read or changed. `tf-config/bin/tf` runs only `projects/<name>`, so these roots run with `terraform -chdir`.

**State is local.** `today/`, `one-shape/` and `forget/` share `tf-config/test-shapes/shapes.tfstate`, and `moved/` has its own `moved.tfstate`. The state bucket's account reaches only the `projects/` and `tenants/` prefixes, so a `test-shapes/` prefix is out of its reach, and throwaway VMs don't belong in the bucket anyway. Git ignores the state files, `spike.tfvars` and `out/`. Don't commit them: the state holds shape-created's rendered user data.

## Before you start

- Run from the laptop, on the VPN: it must reach the ESXi host's API and its host client, as for any `tf-config/bin/tf` run.
- Install **Terraform 1.17.3 exactly**, as Infra CI and the worker use (`terraform version`), plus `jq` and `dig`.
- Use a clone of this pull request's branch. `tf-config/terraform.tfvars` must hold the vSphere and Cloudflare credentials, as `bin/tf` uses them.
- Your SSH key must be one of `admin_ssh_public_keys` in `tf-config/generated/ssh_keys.tfvars`. shape-created gets those keys, and step 3 logs in with yours.
- Keep a local copy of the current promoted image's OVA (`images/output/<version>/<version>.ova`, or the console's Images page).
- Check that nothing already uses the names. Each of these should print nothing, and the host client should list no `shape-*` VM:
  ```sh
  dig +short shape-created-vm.hostilecity.net shape-imported-vm.hostilecity.net
  ls tf-config/test-shapes/*.tfstate 2>/dev/null
  ```

Then set up the shell. Every command below runs from `tf-config/test-shapes/`:

```sh
cd tf-config/test-shapes
mkdir -p out
cat > spike.tfvars <<'TFVARS'
image_ovf = "/absolute/path/to/op-works-<version>.ova"

# The steps change these one at a time. Leave each value as the step leaves it.
created_num_cpus       = 1
created_memory         = 2048
created_disk_gb        = 20
imported_num_cpus      = 2
imported_memory        = 2048
imported_disk_gb       = 10
created_disk_label     = "disk0"
imported_disk_label    = "Hard disk 1"
created_keeps_ovf_path = true
moved_disk_label       = "disk0"
TFVARS

# plan and destroy, in one root, with the shared values, the credentials, then the spike's own (later files win).
tfs() { r=$1 c=$2; shift 2; terraform -chdir="$r" "$c" -var-file=../../shared.tfvars -var-file=../../generated/ssh_keys.tfvars -var-file=../../terraform.tfvars -var-file=../spike.tfvars "$@"; }

terraform -chdir=today init
terraform -chdir=one-shape init
terraform -chdir=moved init
terraform -chdir=forget init
```

Warnings about undeclared variables from `shared.tfvars` and `terraform.tfvars` are expected, as with `bin/tf`. Apply each step from its saved plan, `terraform -chdir=<root> apply ../out/<name>.tfplan`, so what's applied is exactly what was recorded. A saved plan takes no `-var-file`.

## Where results go

After every plan, run `./inspect.sh plan <root> out/<name>.tfplan | tee out/<name>.txt`. After every apply that a step says to record, run `./inspect.sh state <root> | tee out/<name>-state.txt`. At the end, post one comment on #239 with:

- each step's `out/<name>.txt`, in a collapsed `<details>` block;
- these plan JSON files, as attachments or a gist, for the disk check's spec fixtures, and no others: `out/2-convert.json`, `out/3-grow-created.json`, `out/3-grow-imported.json`, `out/4-size.json`, `out/5-label-imported.json`, `out/5-label-created.json`, `out/5-shrink-created.json` (if it planned), and `out/7-import-disk0.json` and `out/7-import-hard-disk-1.json` (whichever planned);
- the results table at the end of this runbook, filled in.

**Never post a `.tfplan`, `.tfstate` or `spike.tfvars` file, or raw `terraform show -json` output.** A saved plan and its raw JSON hold every root variable in plain text, the vSphere password and the Cloudflare token included. They also hold shape-created's guestinfo user data, as the state files do. `inspect.sh` writes its JSON without either: it drops the plan's `variables` and every `extra_config`. What remains is the VMs' names, addresses and UUIDs, which are throwaway. Before posting, `grep -l -e password -e api_token -e guestinfo out/*.json` must print nothing.

Don't apply a plan that a step says to only plan.

## 1. Set up with today's modules

1. **Deploy `shape-imported` by hand.** In the ESXi host client, go to Virtual Machines → Create / Register VM → "Deploy a virtual machine from an OVF or OVA file". Use:
   - name `shape-imported`;
   - the OVA (if the wizard refuses an OVA this size, run `tar -xf <version>.ova` and select the `.ovf` and `.vmdk` instead);
   - datastore `datastore1`;
   - network Protected Network;
   - **Thin** disk provisioning;
   - power on.

   Don't change its CPU, memory or disk: they stay as the image has them (2 CPUs, 2048 MB, 10 GB), which `spike.tfvars` matches. Wait until the host client shows the VM's IP address. Its record is made from that address, and without one the apply fails.
2. **Plan stage 1.**
   ```sh
   tfs today plan -out=../out/1-setup.tfplan
   ./inspect.sh plan today out/1-setup.tfplan | tee out/1-setup.txt
   ```
   **Must show:** `module.shape-imported.vsphere_virtual_machine.vm` imported (id `/ha-datacenter/vm/shape-imported`), and three creates: `module.shape-created.vsphere_virtual_machine.this`, `module.shape-created.cloudflare_record.this[0]` and `module.shape-imported.cloudflare_record.this`. Plan: 1 to import, 3 to add, 0 to destroy. If the import also plans an in-place update of `shape-imported`, record which attributes change. A `guest_id` the host client set differently is acceptable. Stop on anything else.
3. **Apply and record.**
   ```sh
   terraform -chdir=today apply ../out/1-setup.tfplan
   ./inspect.sh state today | tee out/1-state.txt
   tfs today plan     # No changes
   ```
   **Record**, for both VMs: the vSphere UUID, each disk's `label`, `size` and `keep_on_remove`, and whether `ovf_deploy` and `datacenter_id` are in state. Expected: shape-created has `"disk0"`, `ovf_deploy` and `datacenter_id`. shape-imported has `"Hard disk 1"` (vSphere's own label, R103-1), `keep_on_remove false`, and neither `ovf_deploy` nor `datacenter_id`.
4. **Match `spike.tfvars` to state before step 2.** `modules/vm/imported` ignores `disk`, so `tfs today plan` shows no changes even if shape-imported's disk differs from `spike.tfvars`. The one shape doesn't ignore it, so a mismatch would fail step 2's must-pass plan for the wrong reason. In `out/1-state.txt`, check these:
   - shape-imported's disk `size`: set `imported_disk_gb` to it if it isn't 10.
   - shape-created's disk `size` is 20, its `cpus` are 1 and its `memory` is 2048. shape-imported's `cpus` and `memory` match `imported_num_cpus` and `imported_memory`. Set any that differ.
   - Both disks show `thin true`. The one shape leaves `thin_provisioned` at the provider's default, true. If either is `false`, the VM wasn't deployed thin: record it, then go to Cleanup and start again.
   - The labels are `"disk0"` (shape-created) and `"Hard disk 1"` (shape-imported). If shape-imported's isn't, set `imported_disk_label` to the label state shows, if it's one of the two, and record it. Otherwise stop and record it.

From here on, run only `one-shape/` (and `moved/` and `forget/` in step 7). **Never run `today/` after step 2's apply.** Its `modules/vm/imported` has no `moved` block back. So it would plan to destroy shape-imported, now at `.this` in state, and import it again at `.vm`.

## 2. No-change conversion of each (must pass)

```sh
tfs one-shape plan -out=../out/2-convert.tfplan
./inspect.sh plan one-shape out/2-convert.tfplan | tee out/2-convert.txt
```

**Must show exactly two moves, and nothing else:**

- `module.shape-imported.vsphere_virtual_machine.vm has moved to module.shape-imported.vsphere_virtual_machine.this`
- `module.shape-imported.cloudflare_record.this has moved to module.shape-imported.cloudflare_record.this[0]`
- for shape-created: nothing at all;
- `Plan: 0 to add, 0 to change, 0 to destroy.` In `inspect.sh`'s summary that reads as 0 to import, add, change or destroy, and 2 moved.

If the plan shows any update, create or destroy, the conversion fails. Record the plan, don't apply it, and go to Cleanup. Otherwise apply it, then check:

```sh
terraform -chdir=one-shape apply ../out/2-convert.tfplan
./inspect.sh state one-shape | tee out/2-state.txt
tfs one-shape plan     # No changes. Your infrastructure matches the configuration.
```

**Record:** both UUIDs match step 1's, and the final plan has no changes.

## 3. A disk grow on each (must pass)

Do one VM at a time. For shape-created, set `created_disk_gb = 22` in `spike.tfvars`, then:

```sh
tfs one-shape plan -out=../out/3-grow-created.tfplan
./inspect.sh plan one-shape out/3-grow-created.tfplan | tee out/3-grow-created.txt
```

**Must show:** one in-place update of `module.shape-created.vsphere_virtual_machine.this`, whose only change is `disk`, and `disk check: grow only: allowed ("disk0" 20 -> 22)`. The disk's `uuid` is the same before and after. Plan: 0 to add, 1 to change, 0 to destroy. Anything else fails the step: don't apply it. Otherwise:

```sh
terraform -chdir=one-shape apply ../out/3-grow-created.tfplan
./inspect.sh state one-shape | tee out/3-grow-created-state.txt
```

Then set `imported_disk_gb = 12`, and do the same with `3-grow-imported`. That plan must show `("Hard disk 1" 10 -> 12)`.

**Record:**
- The host client shows each VM's hard disk 1 at the new size.
- Each VM's vSphere UUID is unchanged in `inspect.sh state`, and nothing was replaced.
- `tfs one-shape plan` shows no changes afterwards.
- The guest, for shape-created only: SSH in as `engineer@<address>` (`terraform -chdir=one-shape output`), then run `lsblk -o NAME,SIZE /dev/sda; df -h /`. Record whether `/` grew without a reboot. If it didn't, run `sudo reboot`, then check again and record that. shape-imported was deployed without cloud-init's keys, so nobody can log in to it. **This spike doesn't cover an imported VM's guest grow:** only its virtual disk is checked. The README's disk-resize runbook grows the filesystem, as it does today.

## 4. CPU and memory on each

Set `created_num_cpus = 2`, `created_memory = 3072` and `imported_memory = 3072`. Then:

```sh
tfs one-shape plan -out=../out/4-size.tfplan
./inspect.sh plan one-shape out/4-size.tfplan | tee out/4-size.txt
terraform -chdir=one-shape apply ../out/4-size.tfplan
tfs one-shape plan     # No changes
```

**Must show:** two in-place updates, changing only `num_cpus` and `memory` (shape-created) and `memory` (shape-imported), with `disk check: disks unchanged`. **Record** whether the provider powered each VM off and on again (the host client's Monitor → Events), and that both UUIDs are unchanged.

## 5. A wrong label (plan only)

Each plan here is recorded and **never applied**. Put each value back before the next one.

| Plan | Set in `spike.tfvars` | Expected |
|---|---|---|
| `5-label-imported` | `imported_disk_label = "disk0"` | The provider's disk diff runs (no `ovf_deploy` in state). `"Hard disk 1"` shows as deleted (`<deleted>`) and a new `disk0` is created. `disk check: REFUSED`. |
| `5-label-created` | `created_disk_label = "Hard disk 1"` | Not known. The provider skips its disk diff while `ovf_deploy` is in state, so this may plan a plain relabel. `disk check: REFUSED` either way. |
| `5-shrink-created` | `created_disk_gb = 20` | Likely plans: the provider's "cannot be shrunk" check is part of the disk diff it skips, and it refuses only at apply (`expandDiskSettings`). `disk check: REFUSED (shrunk)`. |
| `5-shrink-imported` | `imported_disk_gb = 10` | The provider refuses the plan: `virtual disks cannot be shrunk`. |

For each plan:

```sh
tfs one-shape plan -out=../out/<plan>.tfplan
./inspect.sh plan one-shape out/<plan>.tfplan | tee out/<plan>.txt     # skip this if the plan errored: record the error
```

After the last one, put the values back (`"disk0"`, `"Hard disk 1"`, 22 and 12). Then `tfs one-shape plan` must show no changes.

**Record:** each plan's summary, or its error. The plan JSON of `5-label-imported`, `5-label-created` and `5-shrink-created`, and of `3-grow-*`, are the disk check's spec fixtures.

## 6. The OVA after creation

```sh
mv /absolute/path/to/op-works-<version>.ova /absolute/path/to/op-works-<version>.ova.away
tfs one-shape plan                                                  # a: ovf_path still in the call
```

Then set `created_keeps_ovf_path = false`, and plan again with the OVA still moved away:

```sh
tfs one-shape plan -out=../out/6-no-ovf-path.tfplan                 # b: ovf_path dropped, ovf_deploy and datacenter_id ignored
```

Then move the OVA back:

```sh
mv /absolute/path/to/op-works-<version>.ova.away /absolute/path/to/op-works-<version>.ova
tfs one-shape plan -out=../out/6-no-ovf-path-back.tfplan            # c
```

**Record** each plan's result:
- **a** is expected to fail: `ovf/ova file doesn't exist`.
- **b** is the open question. Terraform applies `ignore_changes` before the provider plans, so the provider likely still sees state's `ovf_deploy`, and **b** likely fails the same way. If it does, dropping `ovf_path` from a created VM's file never frees its OVA, and only a forget and re-import (step 7, or a TENANT-MOVE) does.
- **c** should show no changes.

Put `created_keeps_ovf_path = true` back, and check that the OVA is back at its path.

## 7. Import into the one shape (for TENANT-MOVE)

This moves `shape-created` from `shapes.tfstate` to `moved/` in a TENANT-MOVE's order. First `moved/` imports it in the one shape, without `ovf_path`, at the addresses a target root imports a VM at. Then `forget/` forgets it in `shapes.tfstate` with a module-wide `removed { from = module.shape-created; lifecycle { destroy = false } }` block, the forget a source root uses. `forget/` is `one-shape/` without shape-created.

Back up the state, then read the record's import ID:

```sh
cp shapes.tfstate out/shapes-before-forget.tfstate
./inspect.sh state one-shape | grep -A1 'shape-created.cloudflare_record'    # "import id <zone id>/<record id>"
```

Add `created_record_id = "<zone id>/<record id>"` to `spike.tfvars`. Then plan the import with the label the spec used to carry over (`moved_disk_label = "disk0"`):

```sh
tfs moved plan -out=../out/7-import-disk0.tfplan
./inspect.sh plan moved out/7-import-disk0.tfplan | tee out/7-import-disk0.txt
```

The provider's source (`DiskImportOperation`, v2.12.0) labels an imported disk with vSphere's own label, `"Hard disk 1"`, whatever the configuration says. So this plan likely also updates the VM: `"Hard disk 1"` deleted, `disk0` created, `disk check: REFUSED`. **If it shows any disk change, don't apply it.** Set `moved_disk_label = "Hard disk 1"`, then plan again as `7-import-hard-disk-1`. Apply whichever plan shows 2 to import, and 0 to add, change or destroy:

```sh
terraform -chdir=moved apply ../out/<that plan>.tfplan
./inspect.sh state moved | tee out/7-state.txt
tfs moved plan     # No changes
```

If neither plan is clean, record both, apply neither, and skip the rest of this step: `shapes.tfstate` is untouched.

Otherwise, both states now hold shape-created, as they do between a move's steps 1 and 2. Forget it in the shared state:

```sh
tfs forget plan -out=../out/7-forget.tfplan
./inspect.sh plan forget out/7-forget.tfplan | tee out/7-forget.txt
terraform -chdir=forget apply ../out/7-forget.tfplan
```

**The forget plan must show** only `module.shape-created.vsphere_virtual_machine.this` and `module.shape-created.cloudflare_record.this[0]` as `forget` ("will no longer be managed by Terraform"), with 0 to add, change or destroy. Anything else: don't apply it.

From now on, run neither `today/` nor `one-shape/`, which would plan a second shape-created. `forget/` manages shape-imported, and `moved/` manages shape-created.

**Record:**
- Which label imported cleanly.
- That `moved/`'s state has that label, no `ovf_deploy` and no `datacenter_id`, and the same vSphere UUID as in step 2.
- That `moved/`'s next plan shows no changes.
- That the forget planned only forgets, and `tfs forget plan` shows no changes afterwards.

## Cleanup

This removes both VMs, their records and every local file the spike made, from wherever the spike stopped. Check each destroy plan before typing `yes`: it must list only `module.shape-created.*` and `module.shape-imported.*` resources.

0. **Put the shared state back, if step 7 stopped half-way.** If `forget/` was applied but `moved/`'s import wasn't, no state holds shape-created. Restore the backup:
   ```sh
   cp out/shapes-before-forget.tfstate shapes.tfstate
   ```
   In the order step 7 runs, this happens only if a forget was applied by mistake before the import.
1. Make sure the OVA is at its path, and that `created_keeps_ovf_path = true`.
2. If `moved/` was applied, destroy it (shape-created and its record, 2 to destroy):
   ```sh
   tfs moved destroy
   ```
3. Destroy what the shared state still holds, from the last root that applied to it:
   - **`forget/`, if step 7's forget was applied.** It destroys shape-imported and its record.
   - **`one-shape/`, if step 2 was applied.** It destroys shape-imported and its record, and shape-created and its record too if step 7 wasn't applied.
   - **`today/`, if you stopped after step 1's apply.** It destroys both VMs and both records.
   ```sh
   tfs forget destroy      # or: tfs one-shape destroy, or: tfs today destroy
   ```
   `keep_on_remove` is false in every state, so the disks go with the VMs. If step 1's apply never ran, there's nothing to destroy here.
4. **Delete any `shape-*` VM that no state holds.** That includes a `shape-imported` deployed by hand in an abandoned step 1, and a VM left by a failed apply. In the host client, power the VM off (Actions → Power → Power off), then delete it (Actions → Delete). Then, under Storage → datastore1 → Browse, delete any leftover `shape-created` or `shape-imported` folder.
5. **Delete any leftover record.** In the Cloudflare dashboard, under hostilecity.net → DNS → Records, delete `shape-created-vm` or `shape-imported-vm` if either is still there.
6. **Check:**
   - the host client lists no `shape-created` or `shape-imported`;
   - datastore1 has no `shape-*` folder;
   - the Cloudflare dashboard shows neither record, and `dig +short shape-created-vm.hostilecity.net shape-imported-vm.hostilecity.net` prints nothing once the hour's TTL has passed.
7. **Once the results are on #239, remove the local files:**
   ```sh
   rm -rf out spike.tfvars shapes.tfstate* moved.tfstate* today/.terraform one-shape/.terraform moved/.terraform forget/.terraform
   rm -f today/.terraform.lock.hcl one-shape/.terraform.lock.hcl moved/.terraform.lock.hcl forget/.terraform.lock.hcl
   git status --short .       # nothing
   ```

## Results (paste into #239)

| Step | Plan | Result (summary line, or error) | Pass? |
|---|---|---|---|
| 1 | `1-setup` | | set up |
| 1 | state | labels / `keep_on_remove` / `ovf_deploy` / `datacenter_id`, per VM: | |
| 2 | `2-convert` | | **must pass** |
| 3 | `3-grow-created` | UUID same? guest `/` grew (without reboot / after reboot)? | **must pass** |
| 3 | `3-grow-imported` | UUID same? (guest grow not covered: no login) | **must pass** |
| 4 | `4-size` | powered off and on? | |
| 5 | `5-label-imported` | | recorded |
| 5 | `5-label-created` | | recorded |
| 5 | `5-shrink-created` | | recorded |
| 5 | `5-shrink-imported` | | recorded |
| 6 | a / b / c | | recorded |
| 7 | `7-import-disk0` / `7-import-hard-disk-1` / `7-forget` | label that imported cleanly; forget plan only forgets? | recorded |
| Cleanup | | both VMs, records and local state gone | |

**What unblocks VM-ONE-SHAPE:** steps 2 and 3 pass for both VMs. Then the item goes ahead as the spec has it, with these results folded in:
- step 5's JSON as the disk check's fixtures;
- step 6's answer in the spec's OVA note;
- step 7's label in TENANT-MOVE's spec. If `"disk0"` didn't import cleanly, a moved VM's file takes `"Hard disk 1"`, not the source's label.
