# Runner VM: move Deploy's runner off lb (#50)

For the whole order, with the tunnel and lb's retirement, follow [break-out-lb.md](break-out-lb.md). It sends you here for the detail.

CI (Console CI, Infra CI) runs on GitHub's hosted runners, free since the repository is public (owner, 2026-12-06). Only the Deploy workflow needs a runner of the homelab's own, since it reaches the console VM on the LAN. One instance, in a tenant, replaces lb's runner:

| VM | Label | Runs | Reaches |
|---|---|---|---|
| `runner` | `op-works-deploy` | The Deploy workflow | The internet allowlist below, and SSH (22) and HTTPS (443) to the console VM |

`spec/config/workflows_spec.rb` checks that no committed workflow but Deploy asks for `op-works-deploy`. **A label is not a boundary by itself (R118-1, R148-1).** A pull request runs its own copy of the workflows, so one could ask for `op-works-deploy` and run its code on the LAN. The real limits are GitHub's settings:

- **Fork pull requests wait for approval.** Settings → Actions → General → "Require approval for all external contributors". Approve a fork's run only after reading its workflow changes.
- **The runner's group allows only Deploy on main, if the plan has it.** GitHub's docs give "Selected workflows" to GitHub Enterprise only, and groups to runners of the whole organization only, so on Free register the runner to this one repository and skip the group ([break-out-lb.md](break-out-lb.md), 1.1). Where it's offered: in the organization's Settings → Actions → Runner groups, put the runner in a group with "Allow public repositories" on (a group refuses public repositories by default, and Deploy would then wait forever), selected repositories `op-works`, and "Selected workflows" `hostilecity/op-works/.github/workflows/deploy.yml@refs/heads/main`. A pull request's edited workflow is then never given this runner.
- **Who can push.** Main's ruleset lets workflow changes land there only through pull requests. A ruleset on pushes to `.github/workflows/**` isn't offered for a public repository. So without the group's limit, anyone who can push a branch here can run a workflow on the runner: keep that to the owner and the console.
- **What persists.** On a runner instance with docker, after every job a clean-up hook removes the containers, volumes and networks the job started (R118-10). It also prunes images over a week old and the default builder's cache over three days old, and everything unused once the root disk is past 80% (`github_runner_disk_limit`). A daily timer (`op-works-runner-cleanup.timer`) runs the same, skipping while a job runs, so a runner that stopped mid-job is cleaned too. The Docker part (`/usr/local/lib/op-works/runner-docker-cleanup.sh`, its disk limit and the timer) is installed only when the instance's services include docker, and removed when they stop including it (RUNNER-DOCKER-OPTIONAL, #296); the hook itself stays either way, so the runner's `.env` doesn't change. GitHub's runner cleans its own work folder with or without Docker. This is the `github_runner` role's, so it reaches the runner VM, not lb's hand-installed runner (added after lb's disk filled, 2026-12-11).
- **What runs as root.** The runner's user is in the `docker` group only when the instance's services include docker (RUNNER-DOCKER-OPTIONAL, #296). That group is as good as root on the VM, so there a job that wants root can have it, and what follows is defence in depth. Without docker the runner's user is no longer root-equivalent through the docker group, and what follows is what keeps a job from root: the role keeps root from running anything in the runner's folder (which any job can change) once the runner has started. Taking docker out of a runner instance's services takes the user out of the group on the next apply (the role sets the user's whole group list, so it has no other supplementary group), and adding it puts the user in. Since the listener and its jobs keep the groups they started with, the role then restarts the runner once its current job ends (waiting up to 10 minutes, as for a new hook), so jobs lose or gain the group; if a job is still running then, the role says so, and its next run restarts the runner again, since a root-owned marker (`/usr/local/lib/op-works/runner-groups-changed`, like `runner-hook-changed` for the hook) stays newer than the service's start until it has restarted, by the role or by Restart runners on the tab; Docker itself stays installed, as Remove means "stop managing", and the Runner tab then shows it as "Installed, not available to jobs". `installdependencies.sh` runs as root only in the run that unpacks the checked release: if it fails, delete the folder and run the role again. `svc.sh install` runs only before the runner has ever started (a root-owned marker, `/usr/local/lib/op-works/runner-started`). The service is the one `actions.runner.*` unit systemd has, never the folder's `.service`. The clean-up the daily timer runs as root is root's own `/usr/local/lib/op-works/runner-job-completed.sh`. Root still writes some files into the folder (the release, `.op-works-runner`) without following links. To reinstall a runner whose unit is gone, remove the folder and that marker by hand, or retire the VM.
- **Moving the job-completed hook.** A running listener keeps the hook it read when it started. When the role changes the hook in `.env`, it restarts the runner once its job ends, waiting up to 10 minutes. If a job is still running then, the runner keeps the old hook and the role says so; its next run restarts the runner again (the `runner-hook-changed` marker is still newer than the service's start), or use Restart runners on the VM's GitHub runner tab. Once the runner has restarted, the role's next run removes the old hook's files from its folder.
- **Watching it.** The VM's GitHub runner tab in the console shows its status (online, busy or offline), the current job and the last week's jobs, read every 5 minutes and by Refresh (SERVICE-TABS-RUNNER). The scheduled reads don't show in Activity unless one fails or is cancelled (owner, 2026-12-17); the tab links its latest read. Restart runners there waits for each runner's job to end, then restarts it.

The runner is the `github_runner` Ansible role (`ansible/roles/github_runner`). It no longer needs `docker` (RUNNER-DOCKER-OPTIONAL, #296), but this runner lists it, because Deploy's Kamal builds need it. It holds no vSphere, Cloudflare, state-bucket or tunnel credentials.

Until it runs, lb's runner carries `op-works-deploy` (#117). This runbook ends with lb running only cloudflared.

## 1. Create the VM

**Its tenant first.** New instances go only into a tenant (ADR 0023), so the runner needs one of its own: public (ADR 0024 section 5). Step 2 says what it needs.

On that tenant's page, **Request instance**:

| Step | Choose |
|---|---|
| Instance | Name `runner`, 2 vCPU, 4 GB of memory, a 40 GB disk |
| Services | Docker, and the fleet agent. The runner itself isn't offered here: step 3 installs it |

It needs a promoted image (Images). The request opens a change; approving it merges and applies it.

## 2. Firewall (OPNsense)

The runner has a VLAN of its own, so everything it reaches crosses OPNsense, the console's instance included. The tenant's **Access** tab makes these rules, not you by hand:

| It needs | A public tenant | A protected tenant |
|---|---|---|
| DNS and time | Built in | Built in |
| The internet, 80 and 443 | Built in | An outbound rule to an alias for each host below |
| The console's instance: 22 (Kamal) and 443 (`bin/deploy-pause`, R118-4) | **While the console is on a legacy /24:** an outbound rule for each port, to an OPNsense alias you make with its address | The same |
| The fleet agent's API (R118-7) | An outbound rule to fleet-cmdb's exposed HTTPS | The same |
| No other private address: ESXi, OPNsense, other instances | Built in: blocked after the rules above | Built in |

Once the console is in a tenant of its own: expose its HTTPS and add an inbound rule from the runner's tenant there, and add the runner's tenant to `tenant_management` (`tf-config/projects/network/networks.auto.tfvars`), which gives it SSH to every tenant.

**By hand, in a public tenant:** the console writes only rules that allow, so block `storage.googleapis.com` (the Terraform state bucket) and `api.cloudflare.com` yourself. Make an alias of both names, and a block rule to it on the tenant's interface in Firewall → Automation → Filter, with a sequence below 5000. That, and holding no credentials for either, is what keeps the runner out of them. `storage.googleapis.com` shares its addresses with other Google services, so check that a Deploy still works.

Jobs reach GitHub's Actions, artifact and cache hosts, GHCR, Docker Hub's CDN, rubygems.org, pypi.org, releases.hashicorp.com, registry.terraform.io, deb.debian.org and security.debian.org. The instance itself needs download.docker.com (Docker's packages) and raw.githubusercontent.com (installing the fleet agent). Aliases can't follow GitHub's wildcards, so a protected tenant's list may need more after the first Deploy.

To check from it:
- `curl -sI https://github.com` answers.
- `nc -vz <esxi> 443` times out.
- `nc -vz <the console's DNS name> 22` and the same with `443` succeed.
- `curl -s --max-time 5 https://storage.googleapis.com` fails.
- `curl -6 -s --max-time 5 https://github.com` fails (R118-5). If it answers, turn off router advertisements on its VLAN.

## 3. Install the runner

With the GitHub integration set up and its test passing (Settings › Integrations › GitHub: the GitHub App, installed on this repository), open the instance's Services tab in the console and install **GitHub Actions runner**: Account `hostilecity`, Registered to **One repository**, `hostilecity/op-works`, Runners 1, Labels `op-works-deploy` (RUNNER-REGISTRATION-SCOPE). Install Docker on it first, if you didn't choose it in the request: the runner no longer brings Docker by itself (RUNNER-DOCKER-OPTIONAL), and Deploy's Kamal builds need it, so without `docker` the runner would have no Docker, no docker group and no Docker clean-up.

The change's pull request shows the services file, which names the target, count, labels and user, never a token. On apply, the worker mints the runner's registration token with the GitHub App and hands it to the play's environment alone.

## 4. Check it

Check that `runner-1` (the instance's name, then its number) shows as Idle in Settings → Actions → Runners, with its label. Add it to the runner group above, if you have one. The instance's GitHub runner tab shows it Online. A later apply of the same services file reports `changed=0`.

By hand, from `ansible/`, a run needs the token in the environment for each runner it registers (`OP_WORKS_RUNNER_REGISTRATION_TOKEN_1`, a token from the repository's Settings → Actions → Runners → New self-hosted runner; it lasts an hour):

```
OP_WORKS_RUNNER_REGISTRATION_TOKEN_1=… ansible-playbook playbook.yml --limit <its DNS name> --tags docker,github_runner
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
