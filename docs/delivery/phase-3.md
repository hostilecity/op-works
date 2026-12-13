# Phase 3 delivery note: the weekly hardened image

**Status (2026-12-12):** built, reviewed and tested; **acceptance on the console VM is pending.** Of the two things that must happen first, the re-import is done:
- each project has applied the #103 re-import (done 2026-12-12 in fleet, homealert, platform and shadetree; the `reimport.tf` files are removed);
- two Sunday builds have run.

Every Phase 3 pull request had an independent review whose findings were fixed. The parts of AC-3.1 to AC-3.3 that automated tests can prove are recorded with their specs. The parts only the running console and the ESXi host can prove have a checklist, with a blank "Result" for each step. Phase 3 is accepted, and Phase 4 can start, once those are filled in.

Issue: [#38](https://github.com/hostilecity/op-works/issues/38) (P3-ACCEPT). Requirements: [AC-3.1 to AC-3.3](../requirements.md).

## What was built

| Issue | What | Pull requests |
|---|---|---|
| P3-BUILD (FR-3.1, ADR 0005) | The weekly build on the worker: Packer from the latest Debian 13 netinst, its SHA-256 checked against Debian's SHA256SUMS. It runs at main's commit and records each build's facts on Images | #93 |
| P3-HARDEN (FR-3.4) | The CIS-aligned Ansible role in `images/roles/harden`, run inside the build | #94 |
| P3-GATES (FR-3.2, ADR 0014) | A test boot of every build on a throwaway VM from `tf-config/test-boot`, reporting through guestinfo. The gates are: boots, cloud-init completes, disk grows, agent release verifies, and test VM removed. A failed gate fails the build and raises an alert | #108, #110 |
| P3-PROMOTE (FR-3.3) | Promotion with a fresh second factor. Requests use the default. Each instance names its image. OVAs older than the retention that nothing names are deleted | #114 |

The console still changes infrastructure only through pull requests, and applies only merged commits on main. The test boot uses its own scratch state and never touches a project's state. No compliance score or scan is shown: hardening and vulnerability results are fleet-cmdb's (owner, 2026-12-06).

## Acceptance criteria

### AC-3.1: a scheduled build runs without a person, and its page shows every gate's result and the recorded facts

**Proven by tests:**
- `config/recurring.yml` schedules `ScheduledImageBuildJob` for Sundays at 03:00 UTC.
- `spec/jobs/image_build_job_spec.rb` covers the build itself:
  - the latest netinst and its checksum;
  - Packer's arguments, with the secrets only in the environment;
  - the recorded facts (Debian version, ISO and OVA SHA-256, commit, package list, agent release);
  - the test boot's apply and destroy, and every gate recorded.
- `spec/requests/images_spec.rb` checks the image page: the pipeline, each gate's result, the facts, and the log link.
- `spec/services/alerts_spec.rb` checks that a missed week raises `images.overdue`.

**On the console VM** (after two Sundays):

| Step | Result |
|---|---|
| Images lists two consecutive weekly builds started by `system`, with no Build now press between them | |
| Each build's page shows Build from ISO, Harden Applied, and all five gates Passed | |
| Each page records Debian 13.x, the ISO's URL and SHA-256, the OVA's SHA-256, the commit (linked), the package count and the fleet agent release | |
| The run's log on Activity shows the test VM `test-<version>` created and removed; the ESXi host client lists no `test-*` VM afterwards | |

### AC-3.2: a build that fails a gate never becomes the default, and the alert names the gate

**Proven by tests:**
- `spec/jobs/image_build_job_spec.rb` covers failures:
  - a gate the VM reports as failed fails the build and names the gate;
  - a VM that can't be created names the boots gate, and a missing report names cloud-init;
  - timeouts, unreadable reports and a VM left behind each fail;
  - the test VM is removed whatever the result.
- `spec/models/image_spec.rb` checks that only a built image can be promoted; a check constraint refuses promotion of anything else.
- `spec/services/alerts_spec.rb` checks that `images.gate_failed` names the gate and says the default is unchanged.

**On the console VM** (one deliberately failing build):

| Step | Result |
|---|---|
| Press Build now. When the log shows "Test boot: creating test-<version>", power the test VM off in the ESXi host client | |
| The build ends failed; its page names the gate that failed (Boots or cloud-init completes) and why | |
| The alert email arrives with "failed the … gate" in its subject and "the default is unchanged" in its body | |
| Images: the failed build shows no promote form, and the default is still the earlier build | |
| The ESXi host client lists no `test-*` VM: the test VM was removed | |

### AC-3.3: after promoting a build, the next requested VM is built from it, and a VM's page names its image

**Proven by tests:**
- `spec/requests/images_spec.rb` covers promotion:
  - a wrong code is refused, and so is a promote without a code inside the step-up window;
  - after promotion the default changes, and `VmRequest.image` uses it;
  - the list shows Default, In use, Candidate, Built and Retired.
- `spec/requests/instances_spec.rb` checks that the instance page names its image, how old it is and whether it is the default.
- `spec/services/runs/terraform_plan_spec.rb` checks that plans record each instance's OVA from state, or from the plan before the VM exists.
- `spec/models/image_spec.rb` and `spec/jobs/image_build_job_spec.rb` cover retention:
  - an OVA named on main, by a pending change, by an instance or by `console.yml` is never deleted;
  - the default and the newest build are always kept;
  - retirement is re-checked under a lock, and a failure never fails the build.

**On the console VM** (a disposable VM, for example `accept-p3`):

| Step | Result |
|---|---|
| Images → the newest passed build → Approve and promote with a second factor; it shows "The default", and Activity's audit log has `image.promoted` | |
| Instances → Request VM `accept-p3`, project fleet: the form names the promoted image; the pull request's file has `ovf_path` under its folder | |
| After approval and apply, `accept-p3`'s page shows Image: the promoted version, its age, "the default" | |
| Images: the promoted build's Used by counts `accept-p3` | |
| Retire `accept-p3` afterwards | |

## Owner actions before acceptance

1. **Apply the #103 re-import in each project from main on the laptop.** Done 2026-12-12. For each project:
   - back up its state and snapshot its VMs;
   - plan, which should show only imports and forgets, with 0 to add, change or destroy;
   - apply.

   Start with fleet and finish with platform. Don't approve console changes in a project until it is applied.
2. **Run Build now once** to confirm guestinfo works on this ESXi host before the Sundays count.
3. **Fill in the tables above.** Then tick #38's boxes and close it.
