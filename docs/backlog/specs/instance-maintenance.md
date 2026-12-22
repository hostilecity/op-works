# INSTANCE-MAINTENANCE: a maintenance page in place of an instance's app

Implementation details for the GitHub issue with this key. Requirements: FR-4.2, FR-6.8, FR-S.1, FR-S.2, FR-S.4, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21). The inventory is of main at `2f3844a`; paths are under `console/app/` unless they say otherwise.

## What the owner said and agreed to (2026-12-22)

**His words:** "maintenance mode i'd like for a static html page be served instead of the webapp via the tunnel (if configured). maintenance mode can only be set if the VM has a tunnel configured for its app."

**Proposed by the coordinator, and he answered "yes":**

- A quick button, not a change through a pull request, and in the audit log.
- Only when a tunnel hostname points at the instance. The tunnel sends the instance's hostnames to a static page, and back again.
- The page is served from the instance that runs the tunnel, answers 503, and says the site is temporarily unavailable.
- A clear "Maintenance" badge. Later services runs respect it and never quietly turn the app back on.
- If the tunnel is on another instance, the page stays up while the app's instance reboots. On the same one, visitors get Cloudflare's error during a reboot.
- Not chosen: hosting the page at Cloudflare.

The mockups and the questions below wait for his answer.

## Before anything else: no app can use it yet

**On main, no instance's services file lists `cloudflare_tunnel`** (`tf-config/**/*.services.yml`). The tunnel in use runs on `lb`, whose services file lists only Docker. The console can't see a tunnel it didn't install, or its hostnames. Until an app's hostname is a route on a tunnel installed through the console, its instance says "Maintenance needs a tunnel route". Moving the hostnames is separate work, not part of this issue.

## Mockups

In `docs/mockups/console/`: `instance-maintenance.html` (the button), `instance-maintenance-dialog.html` (the dialog), `instance-maintenance-on.html` (on, with the badge), `instance-maintenance-states.html` (every state, Instances and the tunnel's Routes), `maintenance-page.html` (what visitors see).

## Questions for the owner

1. **Can the page be edited?** Suggested: one plain page for every app, kept as a file in this repository. Changing it is a pull request. No editor in the console.
2. **All of an instance's hostnames together, or one at a time?** Suggested: together. It is the instance that is in maintenance.
3. **Turning it on or off restarts the tunnel, so every other site on that tunnel drops briefly. Is that fine?** Suggested: yes. A route change does the same today, and the dialog says so. Avoiding it means running a second copy of the tunnel's program during the switch.
4. **Does it ask for an authenticator code?** Suggested: as he chose for Reboot (2026-12-22): the 8-hour rule, no approval step.

## How it works today

- **Routes** are in the tunnel instance's services file, `{ hostname, vm, port, scheme }`. `vm` can be any instance in any tenant (`models/tunnel_route.rb`, `#targets`). `ansible/inventory.py` (`origins`) adds each one's address. Instance names are unique across tenants, so the routes to an instance are those naming it in any `InstanceService` row.
- **`ExposeRequest`** is about firewall ports, not tunnels. It plays no part here.
- **cloudflared's configuration** is rendered by `ansible/roles/cloudflare_tunnel/templates/config.yml.j2`. Any change to it notifies `Restart cloudflared` (`handlers/main.yml`), a full restart.
- **What a restart does:** cloudflared stops taking requests and waits for those in progress, up to 30 seconds by default ([run parameters](https://developers.cloudflare.com/tunnel/reference/run-parameters/)). Cloudflare suggests a second replica for less downtime, and says long-lived connections are dropped even then ([configuration file](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/do-more-with-tunnels/local-management/configuration-file/)).
- **`http_status:503`** answers with a status and no page, so it can't serve this.
- **Every playbook run** goes through `AnsibleWork#playbook` (`jobs/runs/ansible_work.rb:124`), which already takes extra variables from the worker.

## Where the state lives

In the console's database: a `maintenances` row per instance, by its id, with its state, who turned it on and when, and the result on each tunnel. Git keeps the routes as they are. The state is the instance's, never a list of hostnames.

**The worker passes the names of the instances in maintenance to every run of the tunnel's role**, a check included. The role also keeps them in a root-owned file on the tunnel's instance, `/etc/cloudflared/maintenance.json`. When a run is given no names (one from a laptop), the role uses that file. So a run without the console doesn't turn the app back on either.

**On counts from the moment Turn on is confirmed; off counts only once a run has finished turning it off.** If turning on failed and was put back, it is off.

| What happens meanwhile | Result |
|---|---|
| A services change, install or Check on the tunnel's instance | Given the names. The page stays, and a Check doesn't report it as drift |
| A services change on the app's instance | Doesn't touch the tunnel |
| The hourly plan | Nothing to see: DNS records don't change |
| The configuration on the tunnel's instance is changed by hand | The five-minute `tunnel_read` also reports which hostnames go to the page. If they differ from the state, the instance says so, with Retry |
| A route to the instance is added | It shows the page as soon as it is applied |
| A route is edited to another instance | It follows the new instance |
| The last route, or the tunnel, is removed | Maintenance stays on with no hostnames until someone turns it off. A route added later shows the page |
| The app's instance is rebuilt or moved | Stays on: same row, same name in the route |
| The app's instance is renamed | Stays on: INSTANCE-RENAME's tunnel step passes the new name |
| The app's instance is retired | The page stays while a route still names it, instead of an error |
| The tunnel's instance is rebuilt | The page returns with its services. See [Found on the way](#found-on-the-way) |
| The tunnel's instance is moved | Refused while it has the tunnel, as today (`models/move_request.rb:265`) |
| The tunnel's instance reboots | Its hostnames are down meanwhile. Then the page is back: its unit starts at boot |

## What serves the page

**A small script on Python's standard library, run by its own systemd unit** on the tunnel's instance. Python is there already, since Ansible needs it, so nothing is installed.

- **Rejected:** nginx or Caddy (a package to keep updated for one page), and a socket unit running `cat` (it closes without reading the request, which cloudflared can report as an error of its own).
- **Listens on `127.0.0.1:20250` only.** cloudflared's own metrics use 20241.
- **Answers every path and method with 503** and the same page; HEAD gets no body. It reads and drops a request's body up to a limit, and times out slow clients.
- **Headers:** `Content-Type: text/html; charset=utf-8`, `Cache-Control: no-store`, `Retry-After: 300`, and a `Content-Security-Policy` that allows only the page's own style.
- **The page is one file** with no script, image, font or outside request. It names no instance, console or person.
- **The unit** has the limits of `cloudflared.service.j2`, plus `DynamicUser=yes`, `IPAddressDeny=any`, `IPAddressAllow=localhost`, and low `TasksMax` and `MemoryMax`. The instance's CIS-aligned hardening doesn't change.
- **It runs only while something needs it,** and starts at boot then.

For a hostname in maintenance the configuration's `service` becomes `http://127.0.0.1:20250`, without `originServerName`. The other hostnames keep their lines.

## The build

### One new job type, `maintenance`

Parameters: `tenant`, `instance` (the tunnel's), and `turn_off` (the app instance being turned off, or none). It makes one tunnel match the state, so running it again is safe. Routes on two tunnels mean two runs. It uses the `ansible:<instance>` key of the tunnel's instance, so it never overlaps another Ansible run there.

It plays `ansible/maintenance.yml`, which uses the role's configuration tasks alone, never its package, repository or credential tasks:

1. **Compare.** Render main's configuration with the names as they are now. If it differs from the file on the instance, stop: something on main isn't applied yet, and this run mustn't apply it.
2. **Start the page** and check that it answers 503.
3. **Write** the names and the configuration, keeping the old ones, and validate it (`cloudflared tunnel ingress validate`).
4. **Restart cloudflared** and wait until its `/ready` answers 200, up to a minute.
5. **If 3 or 4 fails,** put the old files back and restart again. After turning off, stop the page once nothing uses it.

"On" therefore means that the tunnel is connected with the new configuration and the page answers on its instance. The console doesn't fetch the public address.

### What blocks it

| When | Words |
|---|---|
| No route on main, in any tenant, names the instance | Maintenance needs a tunnel route |
| A services change or install is running on the tunnel's instance, or it is rebooting | Maintenance after tunnel-1's change (linked) |
| It runs the console | Runs this console: no maintenance. It would hide the button that turns it off |
| Instance access isn't set up | Set up Instance access first |

- **A change waiting for approval** doesn't block it.
- **The app's instance being off, or changing,** doesn't block it: that is what the page is for.
- **Turn off** has no "needs a route" check.

### When it fails

| What happened | The page says |
|---|---|
| The tunnel's instance can't be reached | Didn't turn on: tunnel-1 can't be reached. Nothing changed |
| A step failed and the old configuration is back | Didn't turn on; visitors still get the app. Or didn't turn off; visitors still see the page |
| Main has something not applied there | Didn't turn on: tunnel-1's services have changes to approve first |
| One of two tunnels failed | Which hostname still shows the app. The other keeps the page |
| The connection broke off midway, or putting it back failed | The console can't tell what visitors see now. `tunnel_read` settles it, or Retry |

### Visitors

- **Behind Cloudflare Access,** visitors sign in first, then see the page. A bypass path shows it without signing in. Protection doesn't change.
- **Apps, webhooks and health checks** get a 503 and HTML.
- **Files Cloudflare or a browser cached before** can still be served. `no-store` keeps the page itself from being kept.

### Audit log and Activity

`maintenance.turned_on` and `maintenance.turned_off`, with who, the instance and its hostnames, beside the run's own entries. The runs are under Other activity.

## Chosen while designing

- Maintenance is in the header beside Reboot, and becomes "Turn off maintenance". Both ask first.
- Without a route, the reason takes the button's place, as the screen principles say. A database instance therefore always shows it. If that is noise, it can be left out there.
- The badge doesn't count as "Needs attention" on Instances, and nothing reminds the owner that it is on.
- The console's own instance is refused.
- Reboot's dialog says that visitors keep seeing the page.

## With Reboot

The mockups don't need each other: both pull requests carry the same `instance-actions.css`. Whichever merges second takes main first, as both add a row to the mockups index's one-line table, and adds INSTANCE-REBOOT to this issue's blockers. The build comes after INSTANCE-REBOOT, which makes the header's button, reason and status line.

## Text the build changes

Proposed, not approved, and not changed in the mockup pull request.

**ADR 0001, a new exception:**

> **Exception: maintenance mode (INSTANCE-MAINTENANCE).** Which instances are in maintenance is kept only in the console's database, and turning it on or off changes cloudflared's configuration on the tunnel's instance with no commit and no approval. It can only send a hostname that main already routes to one fixed page on that instance, and back to what main says. DNS, access rules and Cloudflare are not touched. Lost without the console: who turned it on. The tunnel's instance keeps the names.

**ADR 0009, a sentence on what runs:**

> What Ansible applies is main's services file and roles, with one addition from the worker: the instances in maintenance, whose hostnames go to the maintenance page. It isn't part of what an approval binds to, since a services change neither turns it on nor off.

**ADR 0003, one job type:** `maintenance` (tenant, instance, turn_off), Ansible limited to the tunnel's instance.

**ADR 0004** doesn't change: no generated file does.

**`docs/requirements.md`, FR-6.8:**

> - An instance that a console tunnel routes to can be put in maintenance from its page: its hostnames show a static page with a 503, served on the tunnel's instance, until it is turned off. It needs a second factor (FR-S.2), no pull request and no approval. Services runs keep it as it is. (Owner, 2026-12-22)

CODE-DIALOG's table gains the purpose `change_maintenance`, on the 8 hours.

## Hand test, before the build

On a throwaway tunnel with two hostnames, one behind Cloudflare Access:

1. The page and its 503 reach a browser unchanged through Cloudflare. Its documentation doesn't say so plainly, and a custom error rule on the zone could replace it.
2. How long the other hostname is down on a switch, with and without an open WebSocket.
3. A POST with a large body gets the page, not a 502.
4. After a reboot of the tunnel's instance, the page is back.

## Found on the way

**A rebuild of an instance with a tunnel looks broken today.** From the code, not run: `RebuildRequest` doesn't refuse one, the new system disk has no tunnel credential, and only `service_apply` passes it (`jobs/runs/service_apply_job.rb:81`), not the `service_install` that follows a rebuild. The role would stop at "The tunnel's credential isn't on the instance". It needs an issue of its own.

## Risks

- It can't be used by any app until tunnels are installed through the console.
- Each switch interrupts every hostname on the tunnel.
- Turning it on is refused while the tunnel's instance has something from main not applied, which could be in the middle of an incident.
- Someone can forget that it is on.

## Out of scope

A page per app, a schedule or an end time, letting some visitors through, stopping the app, moving hostnames to a console tunnel, hosting at Cloudflare.

## Acceptance criteria

- [ ] The owner has approved the mockups and answered the questions, and the hand test is recorded on the issue. The built screens match at 1400 and 390 px.
- [ ] Every hostname routed to the instance, from any tenant's tunnel, answers 503 with the page, and gets the app again after Turn off.
- [ ] Specs cover each row of the "meanwhile" table that a run can change, and a run given no names.
- [ ] A maintenance run changes nothing on the tunnel's instance but the page, the names and the configuration.
- [ ] A failure says what visitors see, or that it isn't known.
- [ ] The page listens on loopback only. ADR 0001, 0003, 0009 and FR-6.8 say what is above.
