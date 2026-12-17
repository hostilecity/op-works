# RUNNER-DOCKER-OPTIONAL: the GitHub runner without a Docker dependency

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.2). Decisions: [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Runbook: [`runner-vms.md`](../../runbooks/runner-vms.md). Mockups: [`services-v3-marketplace.html`](../../mockups/console/services-v3-marketplace.html), [`services-v3-runner.html`](../../mockups/console/services-v3-runner.html).

The owner (2026-12-16): only some workflows need Docker, so the runner shouldn't require it.

## Today

`ansible/roles/github_runner` was written for the Kamal Deploy runner: its catalog entry has `depends_on: [docker]`, the "Create the runner's user" task puts the runner user in the `docker` group, and the job-completed clean-up hook (and its daily timer) prunes Docker's containers, volumes, networks, images and build cache.

## Change

- `meta/console.yml`: `depends_on: []`. The description no longer says "with Docker".
- The role adds the runner user to the `docker` group, and installs the Docker part of the clean-up, only when the VM has the docker service: `inventory_hostname in groups['docker'] | default([])`, using the per-service groups `ansible/inventory.py` already builds (not whether a `docker` binary happens to exist). The disk-limit clean-up of the work folder stays either way.
- Adding docker to a runner VM later reruns the runner role too, so the group and the clean-up follow. Removing docker needs an explicit task that takes the runner user out of the `docker` group (`ansible.builtin.user` with `append: true` never removes a group) and removes the Docker part of the clean-up.
- **Safer default.** Membership of the `docker` group is root-equivalent on the VM (any job can start a privileged container that mounts `/`). A runner without Docker can't do that, so it is the default; a VM that needs it lists docker explicitly.
- **The op-works Deploy runner keeps Docker.** Its VM doesn't exist yet (OPS-RUNNER-VM; lb's runner is installed by hand): the services file in [`runner-vms.md`](../../runbooks/runner-vms.md) step 3 lists `docker`, because Kamal needs it, and keeps it. This issue waits for that VM, so its check can show no change there.

## Catalog note (ADR 0009)

No change to catalog semantics: `depends_on` still means "must be on the same VM". A role may read whether another service is present to adjust itself, which ADR 0009's notes should say.
