# Runner VMs: move GitHub Actions off lb (#50)

Two VMs in the platform project replace the runner on `lb`, one per trust level (owner, 2026-12-06):

| VM | Label | Runs | Reaches |
|---|---|---|---|
| `runner` | `op-works-deploy` | Pushes to main (Console CI, Infra CI), the whole Deploy workflow | The internet allowlist below, and SSH (22) to the console VM |
| `ci` | `op-works-ci` | Pull requests (Console CI, Infra CI) | The internet allowlist below, and nothing on the LAN |

`spec/config/workflows_spec.rb` keeps the committed workflows' pull-request jobs off `op-works-deploy`. **A label is not a boundary by itself (R118-1).** Anyone who can push a branch can add a workflow that asks for `op-works-deploy`, and GitHub runs the branch's own copy. The real limits are:

- **Who can push.** Today that's the owner and the console's token, and forks are kept off. Add a ruleset on `.github/workflows/**` so workflow changes land only through reviewed pull requests.
- **Where the trusted runner can be used.** If the account's plan offers runner groups limited to selected workflows, put `runner` in a group allowed only `deploy.yml`, `console-ci.yml` and `infra-ci.yml` at `refs/heads/main`.
- **What persists.** After every job, a clean-up hook removes the containers, volumes and networks the job started (R118-10).

Each runner is the `github_runner` Ansible role (`ansible/roles/github_runner`) on top of `docker`. Neither VM holds vSphere, Cloudflare, state-bucket or tunnel credentials.

Until both are running, lb's runner carries both labels (#117). This runbook ends with lb running only cloudflared.

## 1. Create the VMs

On the console, request each VM through Instances → Request VM:

| Name | Project | Network | Size | Disk | Fleet agent |
|---|---|---|---|---|---|
| `runner` | platform | Protected | 2 vCPU, 4 GB | 40 GB | yes |
| `ci` | platform | Private | 2 vCPU, 4 GB | 60 GB (image layers and build cache) | yes |

`runner` sits on protected with the console VM it deploys to. `ci` runs pull-request code, so it sits on private, which takes no inbound traffic from the other networks (owner, 2026-12-06).

A request needs a default image (Images → promote a build, or `default_image` in `console.yml`). Approve it only once the platform project's #103 re-import is applied. Each request opens a pull request; approving it merges and applies it. That pull request's checks run on lb's runner while it carries `op-works-ci`.

## 2. Firewall (OPNsense)

OPNsense filters only traffic that crosses it, so traffic between networks is filtered and traffic within one network isn't. `ci` is on private and `runner` on protected, so anything from `ci` to `runner` or the console VM crosses the firewall (R118-6). Within protected, `runner` reaches the console VM and lb directly; it is the trusted runner. The rules below go on each VM's network interface, matched on its address. Once the console manages access policies, they replace hand-written rules 2 and 3.

For each VM's address, add rules in this order, on the interface its port group uses:

1. Allow DNS (53/udp and 53/tcp) to the LAN resolver.
2. Allow the fleet agent's API (the private address of `fleet-vm.hostilecity.net`, 443/tcp), which both enroll with (R118-7).
3. `runner` needs no rule to reach the console VM: both are on protected. It uses 22/tcp for Kamal and 443/tcp for `bin/deploy-pause` (R118-4).
4. Block every RFC 1918 destination (10/8, 172.16/12, 192.168/16). This keeps them off ESXi, OPNsense's own UI, the other VMs and lb.
5. Block `storage.googleapis.com` (the Terraform state bucket) and `api.cloudflare.com`. Use an FQDN alias, which OPNsense keeps resolved.
6. Allow 443/tcp and 80/tcp out.
7. Block all IPv6 from both VMs, or turn off router advertisements on their VLANs (R118-5).

Rule 6 is wide on purpose. Jobs reach GitHub's ever-changing Actions, artifact and cache hosts, Docker Hub's CDN, rubygems.org, pypi.org, releases.hashicorp.com and registry.terraform.io, and deb.debian.org and security.debian.org. IP aliases can't follow wildcards, so a strict allowlist needs a host- or SNI-filtering proxy, such as Squid in OPNsense. Without one, what keeps these VMs out of the state bucket and the Cloudflare API is rule 5, and holding no credentials for either.

To check from each VM:
- `curl -sI https://github.com` answers.
- `nc -vz <esxi> 443` times out.
- `nc -vz console-vm.hostilecity.net 22` and `nc -vz console-vm.hostilecity.net 443` succeed only from `runner`.
- `curl -s --max-time 5 https://storage.googleapis.com` fails.
- `curl -6 -s --max-time 5 https://github.com` fails.

## 3. Write their services files

From a laptop checkout of main, once both instance files are merged:

```
cd console
bin/rails services:write PROJECT=platform NAME=runner SERVICES='{"docker":{},"github_runner":{"repository":"hostilecity/op-works","labels":["op-works-deploy"],"registration_token":{"secret":"RUNNER_REGISTRATION_TOKEN"}}}'
bin/rails services:write PROJECT=platform NAME=ci SERVICES='{"docker":{},"github_runner":{"repository":"hostilecity/op-works","labels":["op-works-ci"],"registration_token":{"secret":"CI_REGISTRATION_TOKEN"}}}'
```

Commit both files through a pull request. They name the token variables; they never hold a token.

## 4. Install and register

For each VM, get a registration token: the repository's Settings → Actions → Runners → New self-hosted runner. It is the `--token` value and lasts an hour. Then, in `ansible/`:

```
RUNNER_REGISTRATION_TOKEN=… ansible-playbook playbook.yml --limit runner-vm.hostilecity.net --tags docker,github_runner --ask-become-pass
CI_REGISTRATION_TOKEN=… ansible-playbook playbook.yml --limit ci-vm.hostilecity.net --tags docker,github_runner --ask-become-pass
```

Check that both runners show as Idle in Settings → Actions → Runners, with their labels. A second run of either command, with or without the token, should report `changed=0`.

## 5. Move the labels off lb, and the runner

1. In Settings → Actions → Runners, remove the labels `op-works-ci` and `op-works-deploy` from lb's runner.
2. Run a pull request's checks; they should run on `ci`. Push to main (or Deploy → Run workflow); that should run on `runner`. Check that the deploy reaches the console VM.
3. On lb, remove op-works's runner. Shadetree's runner, if lb runs one for `ryaan-anthony/shadetree`, stays until it moves too: that is a registration of its own, and these VMs' firewall rules don't reach the Shadetree VMs yet (R118-8). In op-works's runner folder, as its user:
   ```
   sudo ./svc.sh stop && sudo ./svc.sh uninstall
   ./config.sh remove --token <a removal token from the runner's page in Settings>
   ```
   Then remove that folder.
4. Take Docker off lb, which ran CI until now (R120-4):
   - Delete `tf-config/projects/platform/instance_lb.services.yml` through a pull request.
   - On lb, run `sudo apt purge docker-ce docker-ce-cli containerd.io` and `sudo gpasswd -d engineer docker`, then remove `/etc/apt/sources.list.d/docker.sources` and `/var/lib/docker`.
5. On lb, `systemctl list-units --type=service --state=running` should show cloudflared, and Shadetree's runner if it is still there, and nothing else from Actions.

## Afterwards

- The `ci` VM runs pull-request code as root, through Docker, and keeps its workspaces and images between jobs. The clean-up hook removes what jobs start in Docker, but not what a job changes on the host. Retire it and request it again monthly, or whenever it misbehaves: it holds no secrets, so it is disposable.
- To change a runner's labels or repository, the role refuses and says how. Remove the registration (`./config.sh remove`), then run it again with a new token.
- A new runner release needs no action, because the runner updates itself. `github_runner_version` in the role pins only what a fresh install starts from.
