# Runner VM: move Deploy's runner off lb (#50)

CI (Console CI, Infra CI) runs on GitHub's hosted runners, free since the repository is public (owner, 2026-12-06). Only the Deploy workflow needs a runner of the homelab's own, since it reaches the console VM on the LAN. One VM in the platform project replaces lb's runner:

| VM | Label | Runs | Reaches |
|---|---|---|---|
| `runner` | `op-works-deploy` | The Deploy workflow | The internet allowlist below, and SSH (22) and HTTPS (443) to the console VM |

`spec/config/workflows_spec.rb` checks that no committed workflow but Deploy asks for `op-works-deploy`. **A label is not a boundary by itself (R118-1, R148-1).** A pull request runs its own copy of the workflows, so one could ask for `op-works-deploy` and run its code on the LAN. The real limits are GitHub's settings:

- **Fork pull requests wait for approval.** Settings → Actions → General → "Require approval for all external contributors". Approve a fork's run only after reading its workflow changes.
- **The runner's group allows only Deploy on main.** In the organization's Settings → Actions → Runner groups, put the runner in a group with "Allow public repositories" on (a group refuses public repositories by default, and Deploy would then wait forever), selected repositories `op-works`, and "Selected workflows" `hostilecity/op-works/.github/workflows/deploy.yml@refs/heads/main`. A pull request's edited workflow is then never given this runner.
- **Who can push.** Add a ruleset on `.github/workflows/**` so workflow changes land only through reviewed pull requests.
- **What persists.** On a runner instance with docker, after every job a clean-up hook removes the containers, volumes and networks the job started (R118-10). It also prunes images over a week old and the default builder's cache over three days old, and everything unused once the root disk is past 80% (`github_runner_disk_limit`). A daily timer (`op-works-runner-cleanup.timer`) runs the same, skipping while a job runs, so a runner that stopped mid-job is cleaned too. The Docker part (`/usr/local/lib/op-works/runner-docker-cleanup.sh`, its disk limit and the timer) is installed only when the instance's services include docker, and removed when they stop including it (RUNNER-DOCKER-OPTIONAL, #296); the hook itself stays either way, so the runner's `.env` doesn't change. GitHub's runner cleans its own work folder with or without Docker. This is the `github_runner` role's, so it reaches the runner VM, not lb's hand-installed runner (added after lb's disk filled, 2026-12-11).
- **What runs as root.** The runner's user is in the `docker` group only when the instance's services include docker (RUNNER-DOCKER-OPTIONAL, #296). That group is as good as root on the VM, so there a job that wants root can have it, and what follows is defence in depth. Without docker the runner's user is no longer root-equivalent through the docker group, and what follows is what keeps a job from root: the role keeps root from running anything in the runner's folder (which any job can change) once the runner has started. Taking docker out of a runner instance's services takes the user out of the group on the next apply (the role sets the user's whole group list, so it has no other supplementary group), and adding it puts the user in. Since the listener and its jobs keep the groups they started with, the role then restarts the runner once its current job ends (waiting up to 10 minutes, as for a new hook), so jobs lose or gain the group; if a job is still running then, the role says so, and its next run restarts the runner again, since a root-owned marker (`/usr/local/lib/op-works/runner-groups-changed`, like `runner-hook-changed` for the hook) stays newer than the service's start until it has restarted, by the role or by Restart runner on the tab; Docker itself stays installed, as Remove means "stop managing", and the Runner tab then shows it as "Installed, not available to jobs". `installdependencies.sh` runs as root only in the run that unpacks the checked release: if it fails, delete the folder and run the role again. `svc.sh install` runs only before the runner has ever started (a root-owned marker, `/usr/local/lib/op-works/runner-started`). The service is the one `actions.runner.*` unit systemd has, never the folder's `.service`. The clean-up the daily timer runs as root is root's own `/usr/local/lib/op-works/runner-job-completed.sh`. Root still writes some files into the folder (the release, `.op-works-runner`) without following links. To reinstall a runner whose unit is gone, remove the folder and that marker by hand, or retire the VM.
- **Moving the job-completed hook.** A running listener keeps the hook it read when it started. When the role changes the hook in `.env`, it restarts the runner once its job ends, waiting up to 10 minutes. If a job is still running then, the runner keeps the old hook and the role says so; its next run restarts the runner again (the `runner-hook-changed` marker is still newer than the service's start), or use Restart runner on the VM's GitHub runner tab. Once the runner has restarted, the role's next run removes the old hook's files from its folder.
- **Watching it.** The VM's GitHub runner tab in the console shows its status (online, busy or offline), the current job and the last week's jobs, read every 5 minutes and by Refresh (SERVICE-TABS-RUNNER). The scheduled reads don't show in Activity unless one fails or is cancelled (owner, 2026-12-17); the tab links its latest read. Restart runner there waits for the current job to end, then restarts the service.

The runner is the `github_runner` Ansible role (`ansible/roles/github_runner`). It no longer needs `docker` (RUNNER-DOCKER-OPTIONAL, #296), but this runner lists it, because Deploy's Kamal builds need it. It holds no vSphere, Cloudflare, state-bucket or tunnel credentials.

Until it runs, lb's runner carries `op-works-deploy` (#117). This runbook ends with lb running only cloudflared.

## 1. Create the VM

On the console, request it through Instances → Request instance:

| Name | Tenant | Network | Size | Disk | Fleet agent |
|---|---|---|---|---|---|
| `runner` | platform (Legacy) | Protected | 2 vCPU, 4 GB | 40 GB | yes |

`runner` sits on protected with the console VM it deploys to.

Since TENANT-RENAME (ADR 0023), a legacy tenant such as platform takes no new VMs: Request instance offers only a new tenant whose root is written (TENANT-CREATE). Until then, a new runner waits for such a tenant; the steps below still hold for the VM and its services once it's requested there.

A request needs a default image (Images → promote a build, or `default_image` in `console.yml`). (Legacy tenant platform's #103 re-import, once a precondition here, was applied on 2026-12-12.) Each request opens a pull request; approving it merges and applies it.

## 2. Firewall (OPNsense)

OPNsense filters only traffic that crosses it, so traffic between networks is filtered and traffic within one network isn't. Within protected, `runner` reaches the console VM and lb directly. The rules below go on its network interface, matched on its address. Once the console manages access policies, they replace hand-written rules 2 and 3.

For its address, add rules in this order, on the interface its port group uses:

1. Allow DNS (53/udp and 53/tcp) to the LAN resolver.
2. Allow the fleet agent's API (the private address of `fleet-vm.hostilecity.net`, 443/tcp), which it enrolls with (R118-7).
3. `runner` needs no rule to reach the console VM: both are on protected. It uses 22/tcp for Kamal and 443/tcp for `bin/deploy-pause` (R118-4).
4. Block every RFC 1918 destination (10/8, 172.16/12, 192.168/16). This keeps them off ESXi, OPNsense's own UI, the other VMs and lb. It can't stop traffic to VMs on the runner's own subnet, which never reaches OPNsense; once tenants land (ACCESS-SEGMENTS, ADR 0021), the runner is requested in its own `ci` tenant on protected, so its VLAN is separate from the console's and lb's.
5. Block `storage.googleapis.com` (the Terraform state bucket) and `api.cloudflare.com`. Use an FQDN alias, which OPNsense keeps resolved.
6. Allow 443/tcp and 80/tcp out.
7. Block all IPv6 from it, or turn off router advertisements on its VLAN (R118-5).

Rule 6 is wide on purpose. Jobs reach GitHub's ever-changing Actions, artifact and cache hosts, Docker Hub's CDN, rubygems.org, pypi.org, releases.hashicorp.com and registry.terraform.io, and deb.debian.org and security.debian.org. IP aliases can't follow wildcards, so a strict allowlist needs a host- or SNI-filtering proxy, such as Squid in OPNsense. Without one, what keeps it out of the state bucket and the Cloudflare API is rule 5, and holding no credentials for either.

To check from it:
- `curl -sI https://github.com` answers.
- `nc -vz <esxi> 443` times out.
- `nc -vz console-vm.hostilecity.net 22` and `nc -vz console-vm.hostilecity.net 443` succeed.
- `curl -s --max-time 5 https://storage.googleapis.com` fails.
- `curl -6 -s --max-time 5 https://github.com` fails.

## 3. Install the runner

With the GitHub integration set up and its test passing (Settings › Integrations › GitHub: the GitHub App, installed on this repository), open the instance's Services tab in the console and install **GitHub Actions runner**: Account `hostilecity`, Registered to **One repository**, `hostilecity/op-works`, Runners 1, Labels `op-works-deploy` (RUNNER-REGISTRATION-SCOPE). Install Docker on it first: the runner no longer brings Docker by itself (RUNNER-DOCKER-OPTIONAL), and Deploy's Kamal builds need it, so without `docker` the runner would have no Docker, no docker group and no Docker clean-up.

The change's pull request shows the services file, which names the target, count, labels and user, never a token. On apply, the worker mints the runner's registration token with the GitHub App and hands it to the play's environment alone.

## 4. Check it

Check that `runner-1` (the instance's name, then its number) shows as Idle in Settings → Actions → Runners, with its label, and add it to the runner group above. The instance's GitHub runner tab shows it Online. A later apply of the same services file reports `changed=0`.

By hand, from `ansible/`, a run needs the token in the environment for each runner it registers (`OP_WORKS_RUNNER_REGISTRATION_TOKEN_1`, a token from the repository's Settings → Actions → Runners → New self-hosted runner; it lasts an hour):

```
OP_WORKS_RUNNER_REGISTRATION_TOKEN_1=… ansible-playbook playbook.yml --limit runner-vm.hostilecity.net --tags docker,github_runner --ask-become-pass
```

## 5. Move the label off lb, and the runner

1. In Settings → Actions → Runners, remove the labels `op-works-ci` and `op-works-deploy` from lb's runner.
2. Run Deploy (Run workflow); it should run on `runner` and reach the console VM.
3. On lb, remove op-works's runner. Shadetree's runner, if lb runs one for `ryaan-anthony/shadetree`, stays until it moves too: that is a registration of its own, and this VM's firewall rules don't reach the Shadetree VMs yet (R118-8). In op-works's runner folder, as its user:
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

- To change the runners' target, count or labels, use Change registration on the instance's GitHub runner tab: each runner re-registers after its running job, and a smaller count removes the highest-numbered runners after theirs. Remove, on the same tab, deregisters every runner. The runners' user is fixed after install.
- A new runner release needs no action, because the runner updates itself. `github_runner_version` in the role pins only what a fresh install starts from.
