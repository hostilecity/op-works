# P3-PROMOTE: promote and retire images

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.3, AC-3.3).

## Scope

- A build that passed every gate is a **candidate**. Its page has an approval form: a fresh second factor (purpose `promote_image`, FR-S.2) makes it the default. Promotion sets `images.promoted_at` and `promoted_by_label` and is audited as `image.promoted` with the previous default. The default is the built, unretired image promoted last.
- Request a VM (`VmRequest.image`) uses the default; before the first promotion it falls back to `default_image` in `console.yml`. Generated instance files keep the path they were created with, so a promotion changes no existing VM.
- Each instance records the OVA its state was created from (`instances.ovf_path`, read by the plan from `ovf_deploy.local_ovf_path`). The instance page names its image, how old it is, and whether it is the default; Images lists how many instances use each build.
- After each successful build, builds older than `image_retention_weeks` (console.yml, default 8) are retired: their `storage/images/<version>` folder is deleted, `retired_at` is set, and `image.retired` is audited as the system. Kept regardless of age: the default, the newest build, any OVA a current instance records, any OVA named by a change not yet applied or applied or failed within the last day (the next plan records it), `default_image` from `console.yml`, and any OVA an instance's file on main names (after a restore the records may not know the instance).
- The vSphere provider stats `local_ovf_path` on every plan, so deleting an OVA a VM still names would break that project's plans. That is why use is read from state and from changes in flight, not from git alone.

## Acceptance criteria

- [x] After promotion, the next requested VM is built from the new image and its page names the image (AC-3.3).
- [x] A build still used by an instance is never removed.
