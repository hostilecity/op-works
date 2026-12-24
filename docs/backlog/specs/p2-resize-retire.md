# P2-RESIZE-RETIRE: resize and retire

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.3, AC-2.2, AC-2.3).

## Context

VMs on the old image do not grow their filesystem by themselves: since [SYSTEM-DISK-GROW](system-disk-grow.md) (2026-12-23) the console does it on every VM.

## Scope

- Changes that need power-off are shown in the plan and need a confirmation.
- Retire requires typing the name, retires the host in fleet-cmdb (ADR 0015), and keeps backups until their policy expires them.

## Acceptance criteria

- [ ] Growing a disk from 40 to 60 GB ends with about 60 GB inside the guest and no shell session (AC-2.2).
- [ ] A capacity overrun, a disk shrink and a protected retire are each refused with the reason (AC-2.3).

## Notes from implementation

- **Screens.** Resize and Retire are cards on the instance page (mockup `instance.html`, cards E and F, PR #90). Each opens a change request that's approved like a request: a plan, a fresh second factor, a merge, then an apply of main.
- **What a change is.** Change requests now have a `kind`: `request`, `resize` or `retire`. Only a request creates a VM, so only a request carries a fleet-cmdb token. The propose run checks each kind against main:
  - a request's file must be new;
  - a resize's file must exist and change;
  - a retire's file must exist.
  Anything else fails the change before a branch is pushed, so a resize can never create a VM and a retire can never miss.
- **The plan is checked too (review R91-2).** Each kind must do one thing to its own instance in every plan the console makes (the pull request's, Plan again's, and the apply's re-plan). A request must create it, a resize must update it in place (or find it already so), and a retire must delete it. A replace, which destroys the VM and its disk, is refused for all three. Other instances' actions come from main and are the operator's to review.
- **One change per file.** Each change writes or deletes exactly one file, as its kind says, and stores its path (`target_path`). A unique partial index allows one pending change per file. Pending means open, or merged and not yet applied. The forms check the same thing under the request lock, after forgetting their first check (review R91-1). Retire runs under that lock as well.
- **Resize** (`ResizeRequest`):
  - **Values.** It writes the instance's file again with the values main has: those of the last change merged for that file, ordered by `merged_at` rather than id (`ChangeRequest.generated_values`), plus the new size. A merged change counts even if its apply failed, because its file is on main. A retire ends the history, so a file by that name afterwards is treated as hand-written (review R91-3). "Now" and the capacity check use the size vSphere last reported.
  - **Where it's refused.** A hand-written file (the six imported VMs) is refused, as the mockup says: convert it to the generated form first. Also refused: an instance not created yet, one whose size isn't known, and one with an open change.
  - **Size choices.** A size from the catalog, or a custom one. An empty disk keeps the current disk, so a catalog size with a smaller default never reads as a shrink.
  - **Size rules.** The disk can't shrink. A protected instance can't lose vCPU or memory either. A size equal to the current one is refused. Capacity is checked net of the current size (`releasing:`), with the same 80% warning and over-total refusal as a request.
  - **Old token variable.** A requested VM's file keeps its token variable, which defaults to null, so a resize plans without a token. `modules/vm` ignores later `extra_config`, so the VM's user data doesn't change.
- **Power-off (FR-2.3).**
  - The plan flags a `vsphere_virtual_machine` update that changes `num_cpus`, `memory` or another setting the provider shuts the VM down for (`TerraformPlan#power_off?`; `PlanSettings::RESTARTS`, from its source at the pinned version, 2026-12-23), and the change stores it as `needs_power_off`. The apply stops for a new approval when its plan would power off an instance the approval didn't name.
  - The approval form then shows "Needs the VM off" and a required confirmation box. Approval without it is refused, by both the controller and `approve!`. The controller checks the box before the second factor, so a missed box doesn't use up the code (review R91-6).
  - The resize form says so ahead of time when vCPU or memory changes. A disk-only resize doesn't need the VM off.
- **Disk growth in the guest (AC-2.2).**
  - `modules/cloud-init` installs a `grow-root` service and timer: five minutes after boot, then every five minutes. It rescans the block devices and runs cloud-init's `growpart` and `resizefs` modules again, so a grown disk reaches the root filesystem with no shell session.
  - This holds only for VMs created with the timer. When a request is applied, the apply records whether main's cloud-init template had it (`guest_grows_disk`, review R91-4). Until SYSTEM-DISK-GROW the console pointed every other VM to a runbook. Now it grows each one's filesystem itself, and nothing on screen reads `guest_grows_disk`.
  - Infra CI renders the template with and without enrollment and parses it as YAML (`modules/cloud-init/tests`, `terraform test`).
- **Retire** (`RetireRequest`):
  - Typing the name is checked again by the server (`ConfirmsName`).
  - It opens a change that deletes the generated file. The apply destroys the VM and its disk.
  - A protected instance is refused on the page, and again by the plan check (`refuse_protected!`). Also refused: a hand-written file, an instance no longer in git, and one with an open change.
- **fleet-cmdb host (ADR 0015, 2026-12-05).** When the retire opens, it copies `fleet_host_id` from the request that created the VM, if the console pre-registered its host. Once the apply has destroyed the VM, it starts a `fleet_retire` run (`fleet_state` retiring), which retires that host by id with `POST /hosts/:id/retire`, passing the hostname, and no other host (review R107-B1: a lookup by name could reach the host of a VM requested again under the name).
  - **Without a stored id** (a VM enrolled by hand, or with a token pasted before ADR 0015), the hostname is looked up (`GET /hosts?hostname=`, one page) only to say what fleet-cmdb has. Nothing is retired by name.
  - **Outcomes,** on the change's fleet-cmdb card: retired (also when it was retired already); by hand (no stored id, or fleet-cmdb's `404` or `422 hostname_mismatch` for the stored host), with a link; absent, a warning that no host has the hostname and that one enrolled under another name is retired by hand; unchecked (the integration wasn't set up); or failed, with the reason.
  - **Failures never touch the VM change.** The change stays applied. "Retire in fleet-cmdb again" is offered after failed or unchecked only, and is refused (and hidden) while an instance or a pending change in any project has the name. It needs no second factor (owner, 2026-12-05), since it acts on the stored host alone. A worker stopping under the run marks it failed too.
  - The retire card on the instance page says the console retires the host it pre-registered, and links the host search for a host enrolled by hand.
- **Backups** don't exist until Phase 5. Their policy keeps them past a retire (P5-POLICIES).
