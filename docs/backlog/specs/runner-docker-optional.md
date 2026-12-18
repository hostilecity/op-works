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
- **The op-works Deploy runner keeps Docker.** Its VM doesn't exist yet (OPS-RUNNER-VM; lb's runner is installed by hand): the services file in [`runner-vms.md`](../../runbooks/runner-vms.md) step 3 lists `docker`, because Kamal needs it, and keeps it. This issue waits for that VM, so its check can show no change there. The owner approved building this issue first (2026-12-18), so it no longer waits: see As built.

## Catalog note (ADR 0009)

No change to catalog semantics: `depends_on` still means "must be on the same VM". A role may read whether another service is present to adjust itself, which ADR 0009's notes should say.

## As built

Built 2026-12-18, ahead of OPS-RUNNER-VM with the owner's approval.

- **No services file needed docker added.** On main no instance's services file lists `github_runner` (lb's runner is installed by hand, and lb's file lists `docker` alone), so no file changed and no generated file was rewritten. The runbook's step 3 still writes the runner VM's file with `docker`, and now says why it must stay.
- **Catalog.** `meta/console.yml` has `depends_on: []`, and its description says to add Docker to the instance for jobs that need it. The marketplace no longer adds Docker with the runner (no "Docker is needed" in the Install dialog), Request instance doesn't add it either, and Docker can be removed from an instance whose only other service is the runner. `ansible/inventory.py` takes a services file with the runner alone.
- **Role.** `github_runner_docker` is `inventory_hostname in groups['docker']`. The user task sets the runner user's whole supplementary group list (`append: false`): `[docker]` with docker, none without, so taking docker out takes the user out of the group on the next apply. The clean-up is split: `runner-job-completed.sh` (the hook in `.env`, always installed, so `.env` never changes with docker and the runner isn't restarted for it) takes the lock, skips a daily run during a job, and runs `/usr/local/lib/op-works/runner-docker-cleanup.sh` if it is there. That script, the disk-limit file and the daily timer are installed only with docker; without it the timer is stopped and disabled and the three are removed (a `Reload systemd` handler). There was no op-works clean-up of the work folder to keep: GitHub's runner cleans its own work folder, with or without Docker, so the hook does nothing on a runner without Docker. The hardening from #312 is unchanged (root's files in `/usr/local/lib/op-works`, the `runner-started` and `runner-hook-changed` markers).
- **Runner tab.** `runner_read.yml` also reports whether the runner's user is in the docker group, and the disk limit only on an instance with docker. The Docker row reads "Installed, not available to jobs" when Docker's service is on the instance but the runner isn't in the group (docker taken out of the services leaves Docker installed, as Remove means "stop managing"); the disk tile drops "cleaned at 80%" without docker. Nothing on the tab says Docker is required.
- **Docs.** The role's header, `runner-vms.md` ("What runs as root", "What persists", step 3) and the OPS-RUNNER-VM spec say the runner user is root-equivalent through the docker group only with docker. ADR 0009 has an amendment, for the owner's approval: a role may read whether another service is on the same instance to adjust itself; `depends_on` keeps its meaning.
- **Checks.** `ansible/tests/test_github_runner.py` evaluates the role's conditions as Ansible would (a runner alone: no docker group, no Docker clean-up tasks, the removal tasks run; with docker: the reverse), runs the hook with a stand-in docker, and reads a runner-alone services file through the inventory. Console specs cover the marketplace installing the runner alone, the request, the dependency list, the read's `not_for_jobs` and the tab's Docker row. A check run (`--check --diff`) on a real runner instance wasn't possible here: none exists yet. When OPS-RUNNER-VM creates it with `docker` in its file, its check should show no change from this.
