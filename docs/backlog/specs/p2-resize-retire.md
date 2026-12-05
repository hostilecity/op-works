# P2-RESIZE-RETIRE: resize and retire

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.3, AC-2.2, AC-2.3).

## Context

VMs on the old image do not grow their filesystem by themselves; the README's disk-resize runbook still applies to them, and the console says so.

## Scope

- Changes that need power-off are shown in the plan and need a confirmation.
- Retire requires typing the name, retires the host in fleet-cmdb, and keeps backups until their policy expires them.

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
- **Resize** (`ResizeRequest`):
  - **Values.** It writes the instance's file again with the values the console last generated it with, taken from the last applied change that wrote it (`ChangeRequest.generated_values`), and the new size. "Now" and the capacity check use the size vSphere last reported.
  - **Where it's refused.** A hand-written file (the six imported VMs) is refused, as the mockup says: convert it to the generated form first. Also refused: an instance not created yet, one whose size isn't known, and one with an open change.
  - **Size choices.** A size from the catalog, or a custom one. An empty disk keeps the current disk, so a catalog size with a smaller default never reads as a shrink.
  - **Size rules.** The disk can't shrink. A protected instance can't lose vCPU or memory either. A size equal to the current one is refused. Capacity is checked net of the current size (`releasing:`), with the same 80% warning and over-total refusal as a request.
  - **Old token variable.** A requested VM's file keeps its token variable, which defaults to null, so a resize plans without a token. `modules/vm` ignores later `extra_config`, so the VM's user data doesn't change.
- **Power-off (FR-2.3).**
  - The plan flags a `vsphere_virtual_machine` update that changes `num_cpus` or `memory` (`TerraformPlan#power_off?`), and the change stores it as `needs_power_off`.
  - The approval form then shows "Needs the VM off" and a required confirmation box. Approval without it is refused, by both the controller and `approve!`.
  - The resize form says so ahead of time when vCPU or memory changes. A disk-only resize doesn't need the VM off.
- **Disk growth in the guest (AC-2.2).**
  - `modules/cloud-init` installs a `grow-root` service and timer: five minutes after boot, then every five minutes. It rescans the block devices and runs cloud-init's `growpart` and `resizefs` modules again, so a grown disk reaches the root filesystem with no shell session.
  - This holds for VMs created from the console's image from now on. VMs on the old image, and those created before this change, use the README's disk-resize runbook. The resize card says which applies: "grows inside the guest" for a file with a console image, the runbook otherwise.
- **Retire** (`RetireRequest`):
  - Typing the name is checked again by the server (`ConfirmsName`).
  - It opens a change that deletes the generated file. The apply destroys the VM and its disk.
  - A protected instance is refused on the page, and again by the plan check (`refuse_protected!`). Also refused: a hand-written file, an instance no longer in git, and one with an open change.
- **fleet-cmdb host.** fleet-cmdb has no operator API yet (FLEET-API). The retire card links to the host's search in fleet-cmdb and asks the operator to retire it there. The console will do it once the API exists.
- **Backups** don't exist until Phase 5. Their policy keeps them past a retire (P5-POLICIES).
