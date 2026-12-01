# OPS-RUNNER-VM: Move the GitHub runner off lb onto its own VM

Implementation details for the GitHub issue with this key (#50). The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal and acceptance criteria live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (NFR-1).

**Deferred by the owner until the platform works** (2026-11-22). Not in any console phase.

## Context

`lb` (platform project) runs both cloudflared and the GitHub Actions self-hosted runner. A workflow that reaches the runner runs on the same machine as the tunnel credentials.

## Scope

- A `runner` VM in the platform project, created through `modules/vm` from the Packer image.
- Register the runner there and remove it from `lb`; update any `runs-on` labels in the app repositories if they change.
- Limit the VM's network to what deploys need (SSH to the app VMs, the container registry, GitHub, and the gem and package registries a Kamal deploy installs from), and write the limits down. Deploys of Shadetree and the console are Kamal runs: the runner needs Ruby and installs Kamal per job, so it must reach rubygems.org and github.com (`setup-ruby` fetches Ruby) as well.

## Acceptance criteria

- [ ] Deploys run on the new VM, and `lb` runs only cloudflared
- [ ] The runner VM cannot reach vSphere, the Terraform state bucket or the tunnel's credentials, and still reaches the app VMs over SSH, GHCR and the package registries Kamal deploys need
