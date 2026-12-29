# Break out lb: the runner, then the tunnel (#50, #357)

`lb` does two jobs today: GitHub's deploy runner, and the Cloudflare tunnel in front of every web app. Each gets an instance of its own in a public tenant of its own (ADR 0024, section 5), and then lb goes.

**The console moved on 2026-12-23** ([move-console-to-tenant.md](move-console-to-tenant.md)): it's in `op-works` (protected, `10.27.192.16/28`), at `10.27.192.19`. **Nobody has run the steps below yet.**

Look first that the move's last steps are finished. On main, `console_vm` in `console/config/console.yml` says `op-works`, the tidy change is applied, and Deploy is on again:

```sh
gh workflow list --all --repo hostilecity/op-works | grep Deploy   # active
```

## At a glance

- [ ] You've answered [the questions](#questions-for-you), and have [the list of hostnames](#before-you-start).
- [ ] **Runner:** its tenant, instance and access are made, and SSH from it works.
- [ ] **Runner:** one Deploy passed on it. Only then is lb's runner removed.
- [ ] **Tunnel:** Cloudflare's signing key and TUNNEL-ROUTE-TAKEOVER are on main and deployed ([what the console can't do yet](#what-the-console-cant-do-yet)).
- [ ] **Tunnel:** its tenant, instance and access are made, and it shows its connections.
- [ ] **Tunnel:** the console trusts its address (a Deploy).
- [ ] **Tunnel:** hostnames moved one at a time, the least important first, the console's last.
- [ ] **lb:** a week with nothing using it. Then it's retired, or moved as it is.
- [ ] **The empty legacy tenant** is deleted, and `legacy_protected` is out of `tenant_management`.

You can stop after any line, for days.

## Questions for you

Nothing here is decided. Each has a suggestion.

1. **The tenants' names?** Suggestion: `runner` and `tunnel`, each holding an instance of the same name. The commands below use those: change them if you choose others.
2. **Sizes?** Suggestion: the runner 2 vCPU, 4 GB and 40 GB, since builds filled lb's disk once. The tunnel 1 vCPU, 1 GB and 20 GB, as lb has.
3. **When?** Suggestion: the runner first, on a day of its own. The tunnel another day, then a week before lb goes.
4. **A new tunnel, or lb moved as it is?** Once its runner is gone, lb is only a tunnel, and **Settings, Move** could take it to the tunnel's tenant. That keeps every hostname with no DNS change, but the console wouldn't manage its routes. Suggestion: a new tunnel for the names it can serve, and lb moved as it is only if some names can't leave it.
5. **Does lb also run Shadetree's runner?** One install serves one repository or organization, so it needs an instance of its own. Suggestion: a second instance in the runner's tenant.
6. **How will you SSH to instances without lb to jump through?** Suggestion: straight from the VPN. Not the runner: it runs CI's code.

## What the console can't do yet

| It can't | So |
|---|---|
| Install Cloudflare Tunnel: Cloudflare's signing key isn't in the role | A pull request adds `ansible/roles/cloudflare_tunnel/files/cloudflare-main.gpg` first. The role's `defaults/main.yml` says how |
| Take over a hostname that points to another tunnel, **until TUNNEL-ROUTE-TAKEOVER (#513) is merged and deployed** | Wait for it. Without it you'd delete the record first: the hostname is down until the change is applied, and for the console's own you couldn't open the page to approve it |
| Take over any other record: one that isn't proxied, or doesn't point to a tunnel | Delete it in Cloudflare, then add the route. That name is down in between |
| Adopt the tunnel you made by hand | The new one is another tunnel. The old one keeps running beside it, which is also the way back |
| Serve two zones from one tunnel | Names in `getshadetree.com` need a second tunnel, on another instance whose own DNS name is in that zone |
| Route a bare domain, such as `getshadetree.com` itself | It stays on lb |
| Route to anything that isn't an instance, or by path, or with a changed Host header | It stays on lb |

## Before you start

In the checkout, on main:

```sh
setopt no_bang_hist interactive_comments          # zsh only
M=~/break-out-lb; mkdir -p "$M"; chmod 700 "$M"   # saved plans hold credentials: never in the checkout
R=hostilecity/op-works
J=engineer@lb.hostilecity.net
C=engineer@console-vm.hostilecity.net
WEB='$(docker ps -qf label=role=web | head -1)'
```

If `ssh "$C"` times out, use `ssh -J "$J" "$C"` here and below.

**What runs on lb.** The `sed` hides the tunnel's token:

```sh
ssh "$J" 'systemctl list-units --type=service --state=running --no-legend; docker ps --format "{{.Names}} {{.Image}}"; sudo ss -tlnp'
ssh "$J" "systemctl cat cloudflared | sed -E 's/(--token[ =])[^ ]+/\1HIDDEN/; s/(TUNNEL_TOKEN=)[^ ]+/\1HIDDEN/'"
```

**The hostnames.** They're in the file its `--config` names (often `/etc/cloudflared/config.yml`), or, with a token, in Cloudflare's dashboard under the tunnel's public hostnames. Write down for each:

- the hostname and its zone;
- where it goes: instance, port, HTTP or HTTPS, and any setting of its own, such as a Host header, a path or "Protect with Access";
- its DNS record's target, `<lb's tunnel ID>.cfargotunnel.com`. It's the way back;
- what this prints. A name behind Access goes to `cloudflareaccess.com`:

  ```sh
  H=<hostname>
  curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' "https://$H/" | cut -d'?' -f1
  ```

**What names lb or an address** in the deploy settings:

```sh
gh variable list --env console --repo "$R"
```

- `TRUSTED_PROXIES` holds lb's address. It changes in [2.3](#23-let-the-console-trust-the-new-tunnel).
- `DEPLOY_HOST`, `DEPLOY_KNOWN_HOSTS`, `ORIGIN_HOST`, `DB_HOST` and `IMAGE_BUILD_HTTP` are about the console, not lb. They're already right after its move.

**If the console's page stops opening,** at any point: in Cloudflare, **DNS**, set its record's target back to lb's tunnel. If that's not it, `ssh "$C"` still works, since SSH doesn't use the tunnel.

## 1. The runner

[runner-vms.md](runner-vms.md) has the detail. This is the order, and what changes now that the console is in a tenant.

### 1.1 What GitHub's Free plan gives you

Checked in GitHub's docs, 2026-12-23. This is #150.

| | On Free, with this public repository |
|---|---|
| Runner groups | Yes, [since 2024](https://github.blog/changelog/2024-10-17-actions-runner-groups-now-available-for-organizations-on-free-plan). [One page](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/manage-access) says Free in one place and Team in another for extra groups. They hold an organization's runners, not one repository's |
| A group limited to `deploy.yml` on main | **No,** by the docs: only GitHub Enterprise's pages have it |
| A rule on `.github/workflows/**` pushes | **No.** [Push rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets) are for private and internal repositories on paid plans |
| Rules on main, and approval for outside pull requests | Yes. Both are on |
| Secrets only for main, through the `console` environment | [Yes](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments). Check **Settings, Environments, console** allows `main` only |

**So register the runner to the one repository.** A group would add nothing here. What's left open: anyone who can push a branch to op-works can run a workflow on this runner. Today that should be you and the console's GitHub app only, so keep it so, and read a pull request's workflow changes before you approve its run.

If **New runner group** (the organization's **Settings, Actions, Runner groups**) does show **Workflow access**, use it: register the runner to the whole organization in 1.3, and give its group op-works only, public repositories allowed, and `hostilecity/op-works/.github/workflows/deploy.yml@refs/heads/main`.

### 1.2 Tenant, instance, access

1. **Tenants, Create tenant:** `runner`, **Public**. Its page then shows its interface (`opt…`) and network.
2. **Request instance** there: `runner`, question 2's size, with Docker and the fleet agent.
3. **SSH.** Add its tenant to `tenant_management` in `tf-config/projects/network/networks.auto.tfvars`, in a pull request, with its own interface and network. Leave the others:

   ```
   runner = { interface = "<opt…>", net = "<its /28>" }
   ```

   This lets it SSH to every tenant, which is how deploys reach their instances. After the merge, on main:

   ```sh
   git pull
   tf-config/bin/tf network init -input=false
   tf-config/bin/tf network plan -out="$M/mgmt.tfplan"
   ```

   The plan must only add `ssh_from_management["runner"]`, one per tenant. Then:

   ```sh
   terraform -chdir=tf-config/projects/network apply "$M/mgmt.tfplan"
   ```
4. **HTTPS to the console.** On the console's instance, **Network, Expose port**, HTTPS 443. Then on `op-works`'s **Access** tab, **Add inbound rule**: from tenant `runner`, to that port.
5. **The fleet agent.** On `runner`'s **Access** tab, **Add outbound rule** to fleet's exposed HTTPS.
6. **By hand,** the block for the state bucket and Cloudflare's API: runner-vms.md, step 2.

**Check,** on the runner (`ssh -J "$J" engineer@<its DNS name>`):

```sh
for p in 22 443; do timeout 5 bash -c "</dev/tcp/console-vm.hostilecity.net/$p" && echo "ok $p" || echo "FAIL $p"; done
curl -sI --max-time 10 https://github.com | head -1
```

Also on the console: `ssh "$C" "grep -c from= ~/.ssh/authorized_keys"` prints `0`. If not, a deploy key is tied to lb's address.

**Way back:** nothing uses it yet. Remove the rules and the `tenant_management` line, retire the instance, delete the tenant.

### 1.3 Install it, and prove one Deploy

1. On the instance's **Services** tab, install **GitHub Actions runner**: account `hostilecity`, **One repository** `hostilecity/op-works`, 1 runner, label `op-works-deploy`.
2. In GitHub, **Settings, Actions, Runners**: `runner-1` is Idle. Now edit **lb's** runner and take the label `op-works-deploy` off it. Leave the runner itself.
3. **Actions, Deploy, Run workflow** on `main`.

**Check:** the run is green, each job's **Set up job** names `runner-1`, and the console opens.

**Way back:** put the label back on lb's runner, and take it off `runner-1`. Run Deploy.

### 1.4 Take the runner off lb

Once a Deploy after a normal merge has passed too: runner-vms.md, step 5, points 3 to 5. Leave Shadetree's runner until it has its own place, and keep Docker if cloudflared runs in a container.

**Check:** `ssh "$J" "systemctl list-units 'actions.runner.*' --no-legend"` lists nothing of op-works's.

**Way back:** from here on, a new runner on lb means registering it again by hand.

## 2. The tunnel

It needs no inbound rule and no port forward: cloudflared only connects out.

### 2.1 Tenant, instance, service

1. **Settings, Integrations, Cloudflare, Test the saved settings:** it must list Cloudflare Tunnels. If not, give the token **Account, Cloudflare Tunnel, Edit**.
2. **Create tenant:** `tunnel`, **Public**. Don't add it to `tenant_management`: it has no reason to SSH anywhere.
3. **Request instance** there: `tunnel`, question 2's size, DNS zone `hostilecity.net`. Its zone is the only one its tunnel can serve.
4. On the tenant's **Access** tab, **Add outbound rule**: alias `Cloudflare`, port 7844, **TCP/UDP**. Ports 80 and 443 are built in.
5. On the instance's **Services** tab, install **Cloudflare Tunnel**, with a tunnel name that lb's doesn't have.

**Check:** its **Tunnel** tab shows 4 of 4 connections, and no routes.

**Way back:** remove the service, retire the instance, delete the tenant. No hostname has moved.

### 2.2 Let it reach the apps

lb reaches most apps through the legacy network's allow-all rule. The new tunnel has nothing until you add it. On each app's tenant, **Access, Add inbound rule**, from tenant `tunnel`:

| To | Port |
|---|---|
| `console`, in `op-works` | 443, exposed in 1.2 |
| `shadetree` and `stg-shadetree` | 443, exposed already. Leave the rule from `lb` for now |
| Every other instance on your list, such as fleet or security | Its port. Expose it first |

**Check** each app, from the tunnel's instance. It proves the rule, and that the app's certificate covers its public name, which the console's tunnel insists on:

```sh
ssh -J "$J" engineer@<the tunnel's DNS name>
A=<the app's DNS name>; H=<its public hostname>
openssl s_client -connect "$A:443" -servername "$H" </dev/null 2>/dev/null | openssl x509 -noout -issuer -enddate -checkhost "$H"
```

It must say `does match certificate`, with an issuer that's Cloudflare or another public one. **Look hard at the console's:** Deploy checks its certificate for `ORIGIN_HOST` only. If `APP_HOST` isn't covered, make an Origin certificate for both names, set `TLS_CERT` and `TLS_KEY`, and run Deploy.

**Way back:** remove the rules.

### 2.3 Let the console trust the new tunnel

The console believes a visitor's address (`X-Forwarded-For`) only from the proxies in `TRUSTED_PROXIES`. Add the tunnel's tenant beside lb. A whole `/28` is fine while the tunnel is alone in it, and it survives a new address:

```sh
gh variable set TRUSTED_PROXIES --env console --repo "$R" --body "172.30.9.0/24,<lb's address>,<the tunnel tenant's /28>"
```

Keep whatever else it holds today. Then run Deploy.

- **Shadetree and any other app** may name lb's address in their own settings too. Look there before you move their names.
- **Nothing to do for the idle timeout** (`KAMAL_PROXY_IDLE_TIMEOUT`, 120 seconds): the new cloudflared keeps connections for 90, as lb's does.

**Check:** Deploy is green, and the console still opens through lb.

**Way back:** set the old value, and run Deploy.

### 2.4 Move the hostnames, one at a time

Least important first: a name nobody uses, then staging, then the rest. **The console's own is last.** Nobody has moved one yet, so make the first one that doesn't matter, and send it back once too.

**Access protection stays.** Cloudflare Access goes by hostname, not by tunnel, so don't touch its applications. The exception is "Protect with Access" set on lb's tunnel: the new one has no such second check.

**Don't delete a hostname from lb's tunnel.** It's the way back.

For each one:

1. On the tunnel's **Tunnel** tab, **Add route**: the hostname, its instance, port and origin. Leave its DNS record alone.
2. The change must say **Points to another tunnel → Points to this tunnel**, and nothing listed that you don't expect. It also says where to point the record to send it back.
3. Approve it. The console gives the new tunnel the route, checks that it's connected, and only then moves the record, in place. If the record changed meanwhile, or the tunnel isn't ready, nothing moves.

**Check:** the `curl` from [Before you start](#before-you-start) prints what it did before, **Access's address included**. If a protected name answers `200` with no redirect, go back at once. Then sign in and use the app. Wait a day before the next important one.

**Way back,** within minutes, in this order:

1. In Cloudflare, **DNS**, set the record's target to lb's tunnel again. The name is back on lb at once.
2. On the **Tunnel** tab, which may say **Drifted**, remove the route soon: until then the next apply in that tenant moves the name again. The change must say the DNS record is **Left as it is**. If it says **Deleted**, reject it: step 1 isn't done.

### 2.5 The console's own hostname

As for the others, last. Before you approve the change:

- 2.2's certificate check passed for it, and 2.3 is deployed. The change warns if the console doesn't trust the tunnel yet;
- copy the old target from the change's page, since that page is what may stop;
- have Cloudflare's **DNS** page open, signed in, at the console's record;
- check that `ssh "$C"` works.

Your sign-in stays, and so does Cloudflare Access's: the address is the same. The page may stop for a moment, or not at all. The change finishes by itself, since the worker doesn't use the tunnel: open its page again to see how it ended.

**Check:** sign in from a private window. Then the console must see your own public address, not one in `10.28.` or `10.27.`:

```sh
ssh "$C" "docker logs --since 5m $WEB 2>&1 | grep 'Started GET' | tail -3"
```

**Way back:** as for the others, in Cloudflare. lb is still trusted.

## 3. lb

### 3.1 What still needs it

Wait a week after the last hostname. Each of these must be true:

- [ ] **No hostname** points at lb's tunnel. In Cloudflare, search each zone's DNS records for its ID.
- [ ] **No runner** is left on it, Shadetree's included.
- [ ] **You don't jump through it.** From your laptop on the VPN, `ssh` to an instance in each tenant works without `-J "$J"`. If not, add the VPN's interface and network to `tenant_management`, as in 1.2.
- [ ] **Nothing else runs there:** the first command in [Before you start](#before-you-start).
- [ ] **Nothing in OPNsense names it:** look for its address in aliases, rules and port forwards.
- [ ] **The rule from `lb`** on shadetree's **Access** tab is removed, and both Shadetree sites still open.
- [ ] **`TRUSTED_PROXIES`** no longer has lb's address, and Deploy has run.

Then try a day without it: `ssh "$J" 'sudo systemctl stop cloudflared'` (or `docker stop` its container), and open every hostname.

**Way back:** start it again.

**If some names can't leave lb,** move it as it is. Tick every box but the first, and skip the day without it. Give tenant `tunnel` an inbound rule to each app those names use, then **Settings, Move** on lb, to `tunnel`. Its names are down while it restarts. Go on to 3.3.

### 3.2 Retire it

There's no way back from this but a new instance. Its tunnel's credential goes with it.

1. If its **Settings** tab says it's protected:

   ```sh
   ssh "$C" "docker exec $WEB bin/rails instances:unprotect TENANT=legacy/platform NAME=lb"
   ```
2. **Settings, Retire**. The plan must destroy only `module.lb`: the instance and its DNS record.
3. In Cloudflare, delete the old tunnel. It should show as down.

**Check:** every hostname opens, and a Deploy passes.

### 3.3 The empty legacy tenant

1. **Image builds** still use the legacy network. Give them their tenant first: [image-tenant.md](image-tenant.md), with a passing build.
2. On platform (Legacy)'s page, press **Check again**, then **Delete**. It's refused, with the reason, while anything is left. Its change removes `tf-config/projects/platform/`, the spike's file included.
3. In a pull request, add `platform` to `deleted_legacy_tenants` in `console/config/console.yml`.
4. Take `legacy_protected` out of `tenant_management`, and apply it as in 1.2. The plan must only destroy `ssh_from_management["legacy_protected"]`, one per tenant.
5. On `op-works`'s **Access** tab, remove the outbound rule to `legacy_protected`.
6. `rm -rf "$M"`.

**Check:** **Check now** on an instance in each tenant passes, and so do a Deploy and an image build.

**Way back:** for 4 and 5, put the line and the rule back. The tenant doesn't come back.

What's left of the old networks is LEGACY-REMOVAL's (#308).
