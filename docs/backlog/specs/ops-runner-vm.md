# OPS-RUNNER-VM: Move the GitHub runner off lb onto its own VM

Implementation details for the GitHub issue with this key (#50). The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal and acceptance criteria live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (NFR-1).

**Started 2026-12-06** (owner): the free plan's hosted Actions minutes ran out, so CI moved to the homelab's runner (#117). The same day the repository went public and CI moved to GitHub's hosted runners (#148), so only Deploy needs a homelab runner. Not in any console phase.

## Context

`lb` (platform project) runs both cloudflared and the GitHub Actions self-hosted runner. A workflow that reaches the runner runs on the same machine as the tunnel credentials.

## Scope

- A `runner` VM in the platform project, created through `modules/vm` from the Packer image.
- Register the runner there and remove it from `lb`; update any `runs-on` labels in the app repositories if they change.
- Limit the VM's network to what deploys need (SSH to the app VMs, the container registry, GitHub, and the gem and package registries a Kamal deploy installs from), and write the limits down. Deploys of Shadetree and the console are Kamal runs: the runner needs Ruby and installs Kamal per job, so it must reach rubygems.org and github.com (`setup-ruby` fetches Ruby) as well.

## Design (owner, 2026-12-06)

- **One VM.** `runner` (label `op-works-deploy`) runs the Deploy workflow; CI runs on GitHub's hosted runners (#148). `spec/config/workflows_spec.rb` keeps the committed workflows other than Deploy off `op-works-deploy`. That label is not a boundary on its own: the runbook adds fork-PR approval, a runner group limited to `deploy.yml` on main, and a workflow ruleset. It is requested through the console, in platform, on protected. (A second VM, `ci`, for pull requests was planned until CI moved to hosted runners.)
- **The runner role.** It is `ansible/roles/github_runner` (catalog entry `github_runner`, no dependency since RUNNER-DOCKER-OPTIONAL, built first on 2026-12-18 with the owner's approval). It installs the pinned release, checked by SHA-256, as its own user, in the docker group only on an instance that lists docker, which this VM's services file does for Kamal. It registers once with a one-hour token, which a secret input names and the run reads from the environment, then runs the runner under systemd. Host tools are limited to what jobs run outside containers: git, curl, openssl, openssh-client, and Ruby with a compiler and headers for Kamal's native gems. With docker, a job-completed hook removes what each job started in Docker. A change to a registered runner's labels or repository fails with the steps to register it again.
- **The services files** are written by `bin/rails services:write` until P4-INSTALL's form does it.
- **Network limits** are OPNsense rules, written down in [`docs/runbooks/runner-vms.md`](../../runbooks/runner-vms.md): DNS; the fleet agent's API; SSH and HTTPS to the console VM; no RFC 1918; the state bucket and Cloudflare API denied; HTTPS out; no IPv6. Shadetree's runner stays on lb until it moves.

## Acceptance criteria

- [ ] Deploys run on the new VM, and `lb` runs only cloudflared
- [ ] The runner VM cannot reach vSphere, the Terraform state bucket or the tunnel's credentials, and still reaches the app VMs over SSH, GHCR and the package registries Kamal deploys need
