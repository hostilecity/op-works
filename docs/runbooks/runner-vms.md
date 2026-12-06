# Runner VMs: move GitHub Actions off lb (#50)

Two VMs in the platform project replace the runner on `lb`, one per trust level (owner, 2026-12-06):

| VM | Label | Runs | Reaches |
|---|---|---|---|
| `runner` | `op-works-deploy` | Pushes to main (Console CI, Infra CI), the whole Deploy workflow | The internet allowlist below, and SSH (22) to the console VM |
| `ci` | `op-works-ci` | Pull requests (Console CI, Infra CI) | The internet allowlist below, and nothing on the LAN |

`spec/config/workflows_spec.rb` keeps pull-request jobs off `op-works-deploy`. Each runner is the `github_runner` Ansible role (`ansible/roles/github_runner`) on top of `docker`. Neither VM holds vSphere, Cloudflare, state-bucket or tunnel credentials.

Until both are running, lb's runner carries both labels (#117). This runbook ends with lb running only cloudflared.

## 1. Create the VMs

On the console, request each VM through Instances → Request VM:

| Name | Project | Size | Disk | Fleet agent |
|---|---|---|---|---|
| `runner` | platform | 2 vCPU, 4 GB | 40 GB | yes |
| `ci` | platform | 2 vCPU, 4 GB | 60 GB (image layers and build cache) | yes |

A request needs a default image (Images → promote a build, or `default_image` in `console.yml`). Approve it only once the platform project's #103 re-import is applied. Each request opens a pull request; approving it merges and applies it. That pull request's checks run on lb's runner while it carries `op-works-ci`.

## 2. Firewall (OPNsense)

OPNsense filters only traffic that crosses it. If the `public` port group is one VLAN shared with the app VMs, traffic between VMs on it never reaches the firewall. In that case, give the runners a VLAN and port group of their own first.

For each VM's address, add rules in this order, on the interface its port group uses:

1. Allow DNS (53/udp and 53/tcp) to the LAN resolver.
2. `runner` only: allow 22/tcp to the console VM.
3. Block every RFC 1918 destination (10/8, 172.16/12, 192.168/16). This keeps them off ESXi, OPNsense's own UI, the other VMs and lb.
4. Allow 443/tcp and 80/tcp out. To narrow this further, use an alias of the hosts jobs need: github.com, api.github.com, *.githubusercontent.com, *.actions.githubusercontent.com, ghcr.io and pkg-containers.githubusercontent.com, registry-1.docker.io, auth.docker.io and production.cloudflare.docker.com, rubygems.org and index.rubygems.org, pypi.org and files.pythonhosted.org, releases.hashicorp.com and checkpoint-api.hashicorp.com, and deb.debian.org.

To check from each VM:
- `curl -sI https://github.com` answers.
- `nc -vz <esxi> 443` times out.
- `nc -vz console-vm.hostilecity.net 22` succeeds only from `runner`.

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

Check that both runners show as Idle in Settings → Actions → Runners, with their labels. A second run of either command should report `changed=0`.

## 5. Move the labels off lb, and the runner

1. In Settings → Actions → Runners, remove the labels `op-works-ci` and `op-works-deploy` from lb's runner.
2. Run a pull request's checks; they should run on `ci`. Push to main (or Deploy → Run workflow); that should run on `runner`. Check that the deploy reaches the console VM.
3. On lb, remove the runner. In its runner folder, as its user:
   ```
   sudo ./svc.sh stop && sudo ./svc.sh uninstall
   ./config.sh remove --token <a removal token from the runner's page in Settings>
   ```
   Then remove that folder.
4. On lb, `systemctl list-units --type=service --state=running` should show cloudflared and nothing from Actions.

## Afterwards

- The `ci` VM keeps workspaces and images between jobs. It holds no secrets, but if it misbehaves, retire and request it again: it is disposable.
- A new runner release needs no action, because the runner updates itself. `github_runner_version` in the role pins only what a fresh install starts from.
