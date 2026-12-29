# TENANT-MOVE spike: a VM moved across Terraform states (#240)

TENANT-MOVE (#240, [spec](../backlog/specs/tenant-move.md), [ADR 0023](../decisions/0023-tenants-own-roots-cross-state-moves.md) point 5) moves a VM from one tenant's root into another's with `import` blocks in the target and a `removed` block in the source. Its console code is built against plan shapes taken from VM-ONE-SHAPE's spike step 7 (#239). This spike records them again on the real ESXi host, for a VM the console created and one imported by hand, and proves:

1. one apply of a saved plan imports a VM and its record and moves its network card in place;
2. when that card's update fails, the imports stay in state, and `terraform state rm` of exactly the import addresses (Abandon) leaves the state as it was;
3. a module-wide `removed { lifecycle { destroy = false } }` plans only `forget`;
4. after the import, the target's plan shows only `network_interface` on the VM, and `content` and `allow_overwrite` on the record;
5. Resize's disk grow on a moved VM is an in-place update of `disk[0].size`.

Steps 1, 3 and 4 must pass. If one fails, stop, record it on #240, and tear down: the move check's allowed shapes would be wrong, and the owner decides again.

It takes about an hour. Nothing outside the kit is touched.

## The kit

Everything is in `tf-config/test-moves/`:

| Path | What it is |
|---|---|
| `source/` | A legacy-style root on Protected Network: `move-created`, deployed from the OVA through `modules/vm` (`disk0`), and `move-imported`, deployed by hand and imported (`Hard disk 1`). State `../source.tfstate`. |
| `target/` | The two VMs as a move's target root writes them: the one shape on the scratch port group, no `ovf_path` or cloud-init, `disk_label = "Hard disk 1"`, with the four `import` blocks a move's `import_<vm>.tf` holds. State `../target.tfstate`. |
| `forget/` | `source/` after the move's commit: no instance files, a `removed` block per VM. Shares `../source.tfstate`. |

**State is local** and git ignores it, with `spike.tfvars` and `out/`. Never post a `.tfplan`, a `.tfstate`, `spike.tfvars` or raw `terraform show -json` output: they hold the credentials and move-created's user data. Post only what the steps below say, with `variables` and every `extra_config` removed (`jq 'del(.variables) | del(.. | .extra_config?)'`).

## Before you start

- Run from the laptop, on the VPN, with **Terraform 1.17.3 exactly**, `jq` and `dig`, from a clone of this pull request's branch. `tf-config/terraform.tfvars` holds the vSphere and Cloudflare credentials, as `bin/tf` uses them.
- Make a scratch port group `t_movespike` on the ESXi host by hand (any free VLAN ID; the VMs need no address on it for steps 1 to 4).
- Keep a local copy of the current promoted image's OVA.
- `dig +short move-created-vm.hostilecity.net move-imported-vm.hostilecity.net` prints nothing, and the host client lists no `move-*` VM.

```sh
cd tf-config/test-moves
mkdir -p out
cat > spike.tfvars <<'TFVARS'
image_ovf = "/absolute/path/to/op-works-<version>.ova"
TFVARS
tfs() { r=$1 c=$2; shift 2; terraform -chdir="$r" "$c" -var-file=../../shared.tfvars -var-file=../../generated/ssh_keys.tfvars -var-file=../../terraform.tfvars -var-file=../spike.tfvars "$@"; }
for r in source target forget; do terraform -chdir=$r init; done
```

Apply each step from its saved plan (`terraform -chdir=<root> apply ../out/<name>.tfplan`), so what's applied is what was recorded.

## 1. The source

1. In the ESXi host client, deploy `move-imported` from the OVA (datastore1, Protected Network, thin, power on).
2. `tfs source plan -out=../out/1-source.tfplan`. Must show: `module.move-imported.vsphere_virtual_machine.this` imported, and creates for move-created's VM and both records. Apply it.
3. Read the record IDs and put them in `spike.tfvars` (each `<zone id>/<record id>`):
   ```sh
   id() { terraform -chdir=source show -json | jq -r --arg m "module.$1" '.values.root_module.child_modules[] | select(.address == $m) | .resources[] | select(.type == "cloudflare_record") | "\(.values.zone_id)/\(.values.id)"'; }
   printf 'created_record_id = "%s"\nimported_record_id = "%s"\n' "$(id move-created)" "$(id move-imported)" >> spike.tfvars
   ```

## 2. A failed card update keeps the import, and Abandon undoes it

1. `tfs target plan -out=../out/2-target.tfplan`, then `terraform -chdir=target show -json ../out/2-target.tfplan | jq 'del(.variables) | del(.. | .extra_config?)' > out/2-target.json`.
2. In the host client, rename the port group `t_movespike` to `t_movespike-gone`. Apply `out/2-target.tfplan`. It must fail on the card's update.
3. `terraform -chdir=target state list > out/2-after-failure.txt`. **Record** which addresses it holds.
4. Abandon, as the console's run does: `terraform -chdir=target state rm -lock-timeout=5m <each import address that state list shows>`. Then `terraform -chdir=target state list` must print nothing. **Record** it.
5. Rename the port group back to `t_movespike`.

## 3. One apply imports and updates (must pass)

1. `tfs target plan -out=../out/3-target.tfplan` and its JSON as in step 2. **Must show**, per VM: the VM imported (`/ha-datacenter/vm/<vm>`) with an in-place update whose only change is `network_interface[0].network_id`; the record imported with an in-place update of `content` (the same address) and `allow_overwrite` only. 4 to import, 0 to add, 4 to change, 0 to destroy. No disk change: the disk check's words would say "relabelled".
2. Apply it. The VMs' cards are now on `t_movespike` (check in the host client). Their vSphere UUIDs (`terraform -chdir=target state show` `uuid`) are the ones `source.tfstate` had. **Record** both.
3. `tfs target plan` must show no changes.

## 4. The source only forgets (must pass)

1. `tfs forget plan -out=../out/4-forget.tfplan` and its JSON. **Must show** 4 to forget, nothing else. Apply it.
2. `terraform -chdir=forget state list` prints nothing; both VMs still run in the host client.

## 5. A disk grow on a moved VM

1. Add `created_disk_gb = 30` to `spike.tfvars`. `tfs target plan -out=../out/5-grow.tfplan` and its JSON. **Must show** one in-place update of `module.move-created.vsphere_virtual_machine.this`, `disk[0].size` 20 to 30, label `Hard disk 1` kept. Apply it; the UUID is unchanged.

## 6. Tear down

Tear down from wherever the spike stopped, then remove the scratch port group, `out/`, `spike.tfvars` and the state files. At the end, `dig +short move-created-vm.hostilecity.net move-imported-vm.hostilecity.net` prints nothing and the host client lists no `move-*` VM.

- **After step 4 (the source forgot both VMs), or after step 5:** `tfs target destroy` removes both VMs and both records.
- **After step 3 was applied but before step 4:** both VMs are in both states. `tfs target destroy` removes the VMs and records; then take them out of the source's state without destroying anything there:
  ```sh
  for vm in move-created move-imported; do
    terraform -chdir=source state rm "module.$vm.vsphere_virtual_machine.this" "module.$vm.cloudflare_record.this[0]"
  done
  ```
  `terraform -chdir=source state list` then shows nothing of either VM.
- **Before step 3 was applied** (including a step 2 that failed and was abandoned): the target's state holds nothing (`terraform -chdir=target state list` prints nothing; if it doesn't, `state rm` what it lists first). `tfs source destroy` removes both VMs and records.
- **`move-imported` was never imported** (step 1 stopped before its apply): delete it in the host client (Actions, Delete), as Terraform doesn't know it. Then `tfs source destroy` for whatever step 1 created.
- **A record left behind** (`dig` still answers): delete `move-created-vm` or `move-imported-vm` in Cloudflare's dashboard (hostilecity.net, DNS).

## Where results go

One comment on #240 with each step's must-show results, the state lists of step 2, the UUIDs of step 3, and the JSON of `out/2-target.json`, `out/3-target.json`, `out/4-forget.json` and `out/5-grow.json` (filtered as above). The console's move-check specs (`console/spec/services/runs/move_check_spec.rb`, `console/spec/support/move_plans.rb`) take their shapes from step 3's and step 4's JSON: if the recorded shapes differ from the ones there, the move check changes before the first real move.
