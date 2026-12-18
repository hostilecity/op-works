# Phase 2 delivery note: requesting, resizing and retiring VMs

**Status (2026-12-04):** built, reviewed and tested; **acceptance on the console VM is pending.** It needs the Phase 1 deploy ([#84](https://github.com/hostilecity/op-works/pull/84), [phase-1.md](phase-1.md)) and the owner actions below. Every Phase 2 pull request had an independent review whose findings were fixed. The parts of AC-2.1 to AC-2.4 that automated tests can prove are recorded with their specs. The parts only the running console and the ESXi host can prove have a checklist, with a blank "Result" for each step. Phase 2 is accepted, and Phase 3 can start, once those are filled in.

Issue: [#33](https://github.com/hostilecity/op-works/issues/33) (P2-ACCEPT). Requirements: [AC-2.1 to AC-2.4, NFR-5](../requirements.md).

## What was built

| Issue | What | Pull requests |
|---|---|---|
| P2-SIZES (FR-2.1) | The size catalog, the host's totals, capacity checks with an 80% warning, and meters on Overview and Settings | #85, #86 |
| P2-GENERATED (FR-2.4, ADR 0004) | Generated `instance_*.tf` files with a checksum header. The writer refuses hand-written or edited files and name conflicts | #87 |
| P2-APPROVE-APPLY (FR-S.2) | Change requests: the propose run (branch, pull request, plan), approval bound to the plan's fingerprint with a fresh second factor, and an apply that merges after Infra CI and applies only main | #88 |
| P2-REQUEST (FR-2.2) | Request a VM: name, project, size, the default image, and the fleet agent with a one-time token sealed to the worker | #89 |
| P2-RESIZE-RETIRE (FR-2.3) | Resize and Retire on the instance page; a power-off confirmation; disks that grow in the guest by themselves | #90, #91 |

The console still changes infrastructure only through pull requests, and applies only merged commits on main. The worker runs only catalog job types. It writes only generated `instance_*` files, and a plan that destroys a protected instance is refused.

## Acceptance criteria

### AC-2.1: a request yields one pull request with one new file, a plan of one VM and one DNS record, and after approval a running VM that resolves as `<name>-vm.hostilecity.net`

**Proven by tests:**
- `spec/requests/vm_requests_spec.rb` covers the form:
  - name, size and capacity checks;
  - the token write-only and never sent back;
  - one change with one generated file, and its propose run.
- `spec/services/generated/*` checks the generated file. It is what `terraform fmt` leaves, calls `modules/vm` and `modules/cloud-init`, and declares the token variable only with the agent.
- `spec/jobs/propose_job_spec.rb` covers the propose run:
  - one commit on a new branch;
  - the pull request;
  - a plan of its head that must create the requested VM (review R91-2);
  - the token in Terraform's environment only, masked in the log;
  - a request refused when its file is already on main.
- `spec/jobs/apply_job_spec.rb`: the merge, the plan of main under the state lock, the apply, the token forgotten, and the instances refreshed.

**On the console VM** (a disposable VM, for example `accept-p2`):

| Step | Result |
|---|---|
| Instances → Request VM: `accept-p2`, project fleet, the smallest size, agent off → Check shows "Fits" → Open pull request | |
| The pull request adds exactly one file, `tf-config/projects/fleet/instance_accept-p2.tf`, and Infra CI passes | |
| The change's plan shows one `vsphere_virtual_machine` and one `cloudflare_record` to add, and nothing else for accept-p2 | |
| Approve with a second factor. The apply run merges, plans main, applies; the instance shows "In step" after its refresh | |
| `dig +short accept-p2-vm.hostilecity.net` returns the VM's address; `ssh engineer@accept-p2-vm.hostilecity.net hostname` prints `accept-p2` | |
| Plan time for one generated file (NFR-5): the propose run's Took on Activity is under two minutes | |

### AC-2.2: growing a disk from 40 to 60 GB through the form ends with about 60 GB inside the guest, with no shell session

**Proven by tests:**
- `spec/requests/resize_retire_spec.rb` covers the resize itself:
  - it writes the file again with main's values and the new disk;
  - it says the disk grows by itself only on a VM created with the grow-root timer;
  - it shows the runbook for every other VM.
- `spec/jobs/propose_job_spec.rb` checks that a resize's plan must update the VM in place; a replace is refused.
- `tf-config/modules/cloud-init/tests/userdata.tftest.hcl` runs in Infra CI. It renders the user data with and without enrollment, and checks that it is YAML with the grow-root timer.

**On the console VM** (`accept-p2` from AC-2.1, created with the timer; give it a 40 GB disk):

| Step | Result |
|---|---|
| Before: `ssh engineer@accept-p2-vm.hostilecity.net df -h /` shows about 40 GB (the only command run in the guest; it reads, changes nothing) | |
| The instance page → Resize: same size, disk 60 → Check shows no power-off notice and "grows inside the guest by itself" → Open pull request | |
| The plan shows accept-p2 updated in place (disk 40 → 60), no replace; approve; the apply succeeds | |
| Within ten minutes, `df -h /` shows about 60 GB; `systemctl list-timers grow-root.timer` shows it ran | |

### AC-2.3: a request over host capacity, a disk shrink, and a retire of a protected instance are each refused with the reason

**Proven by tests:**
- `spec/services/capacity_spec.rb` and `spec/requests/vm_requests_spec.rb` cover capacity: over a total is refused with the numbers, past 80% needs a confirmation, and nothing is requested without totals.
- `spec/requests/resize_retire_spec.rb` covers resize and retire refusals:
  - a disk shrink, a protected shrink and over capacity, each with its reason;
  - a protected retire refused on the page and on the server;
  - hand-written files, and an instance with a change already waiting.
- `spec/jobs/propose_job_spec.rb` and `spec/jobs/apply_job_spec.rb` check that a plan destroying a protected instance is refused before approval and again before the apply.

**On the console VM:**

| Step | Result |
|---|---|
| Request VM with a custom size over the host's memory total → refused, naming the resource, the total and the overrun | |
| accept-p2 → Resize with disk 30 → refused: "Disk can't shrink: 30 GB is less than the 60 GB it has" | |
| `bin/rails instances:protect PROJECT=fleet NAME=accept-p2` → its Retire card says it is protected and offers no button; a POST with the name typed is refused | |
| `bin/rails instances:unprotect PROJECT=fleet NAME=accept-p2`; both changes appear in the audit log | |

### AC-2.4: an apply can't run from an unmerged branch, and an approval without a valid second factor is refused

**Proven by tests:**
- `spec/jobs/apply_job_spec.rb` covers the apply:
  - It merges only the approved head, only after Infra CI passes.
  - It clones main and applies only main's merged commit.
  - If main moved or the plan differs from the approved one, it applies nothing, and the new plan waits for a new approval.
  - A lost merge answer is checked with GitHub.
  - There is no apply without an approval.
- `spec/requests/change_requests_spec.rb` covers approval:
  - a wrong or reused code is refused;
  - an approval needs a fresh code even inside the step-up window;
  - it binds to the plan on the page (a newer plan is refused);
  - a power-off plan needs its confirmation.
- `spec/services/runs_spec.rb` checks that propose and apply accept only a change in the state they act on.

**On the console VM:**

| Step | Result |
|---|---|
| On a waiting change, approve with a wrong code → "Nothing was approved"; the change still waits; the audit log records no approval | |
| The worker's job types: `bin/rails runner 'puts Runs.job_classes.keys'` lists no job that applies a branch, and the apply run's log shows `git clone --branch main` | |
| Push a commit to the change's branch after approving → the apply refuses to merge ("the pull request's head moved after the approval") | |

### One real VM created through the console

| Step | Result |
|---|---|
| A VM meant to stay (for example `stg-fleet`, with the fleet agent and a one-time token from fleet-cmdb) requested, approved and applied | |
| It enrolls: fleet-cmdb shows the host; the instance page shows "Provisioned with the fleet agent" | |

### Cleaning up

| Step | Result |
|---|---|
| accept-p2 → Retire → type the name → approve; the apply destroys the VM and its DNS record; Instances no longer lists it | |

## Left out, and known limits

- **Images.** Every request uses the default image named in `console.yml`; choosing one arrives with weekly builds (Phase 3).
- **Services and backups.** These arrive in Phases 4 and 5. A retire keeps backups, because their policy expires them (P5-POLICIES).
- **fleet-cmdb hosts are retired by hand.** The retire card links to the host. The console will do it once fleet-cmdb has an operator API (FLEET-API).
- **The six imported VMs keep hand-written files.** Resize and Retire refuse them until each is converted to the generated form, in a pull request whose plan shows no changes.
- **Disks grow in the guest only on VMs created with the grow-root timer.** VMs from before it, and the six imported ones, use the README's disk-resize runbook. The resize card says which applies.
- **Changing vCPU or memory powers the VM off and on.** The approval asks for that confirmation. Hot-add isn't used.
- **One pending change per instance.** A second waits until the first is applied, rejected, or failed before its merge.

## Before acceptance: owner actions

1. **The Phase 1 actions** in [phase-1.md](phase-1.md) → "Before acceptance": the deploy, the plain tfvars and lock files, and the ESXi certificate pin.
2. **Give the GitHub token Actions: Read-only**, so the apply can see Infra CI's result before merging. Fine-grained tokens have no Checks permission.
3. **The image.** Copy the Packer OVA onto the worker's volume (`console_worker`, mounted at `/rails/storage`). Set `default_image.ovf_path` and `label` in `console/config/console.yml`.
4. **Shared values.** `admin_ssh_public_keys` is in `tf-config/shared.tfvars` (ADR 0012), and `fleet_agent_version` in `tf-config/generated/fleet_agent.tfvars`, set in Settings, Fleet agent (ADR 0013). Done 2026-12-05. *(Owner, 2026-12-17: the file and the page are gone; the release is chosen when the agent is installed.)*
5. **The host's totals.** Set them in Settings → Sizes and capacity, and add at least one size.
6. **Run the checklists above** and fill in each Result. Then tick #33 and close it.
