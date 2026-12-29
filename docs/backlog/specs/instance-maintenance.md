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

He approved the mockups the same day ("i approve the Maintenance screens"), with the suggested answer to each question: see [Answered](#answered). The rest of this spec, the ADR text included, is how the build does it, and isn't his wording.

## Before anything else: no app can use it yet

**On main, no instance's services file lists `cloudflare_tunnel`** (`tf-config/**/*.services.yml`). The tunnel in use runs on `lb`, whose services file lists only Docker. The console can't see a tunnel it didn't install, or its hostnames. Until an app's hostname is a route on a tunnel installed through the console, its instance shows nothing about maintenance. Moving the hostnames is separate work, not part of this issue. No console tunnel can be installed yet either: the role refuses without Cloudflare's signing key, `files/cloudflare-main.gpg`, which isn't in the repository.

## Mockups

In `docs/mockups/console/`: `instance-maintenance.html` (the button), `instance-maintenance-dialog.html` (the dialog), `instance-maintenance-on.html` (on, with the badge), `instance-maintenance-states.html` (every state, Instances and the tunnel's Routes), `maintenance-page.html` (what visitors see).

## Answered

The owner was asked "do you approve the Maintenance screens, with my suggestions for all four?" and answered "i approve the Maintenance screens" (2026-12-22).

1. **The page can't be edited in the console.** One plain page for every app, kept as a file in this repository. Changing it is a pull request. (JSON in its place, for an API, is [MAINTENANCE-JSON](maintenance-json.md), asked for on 2026-12-27.)
2. **All of an instance's hostnames switch together.** It is the instance that is in maintenance.
3. **Other sites on the tunnel may drop briefly on each switch,** as the tunnel restarts. A route change does the same today, and the dialog says so. No second copy of the tunnel's program is run to avoid it.
4. **It asks for a code under the 8-hour rule** of [CODE-DIALOG](code-dialog.md), as Reboot does. No approval step.

## How it works today

- **Routes** are in the tunnel instance's services file, `{ hostname, vm, port, scheme }`. `vm` can be any instance in any tenant (`models/tunnel_route.rb`, `#targets`). `ansible/inventory.py` (`origins`) adds each one's address. Instance names are unique across tenants, so the routes to an instance are those naming it in any `InstanceService` row.
- **`ExposeRequest`** is about firewall ports, not tunnels. It plays no part here.
- **cloudflared's configuration** is rendered by `ansible/roles/cloudflare_tunnel/templates/config.yml.j2`. Any change to it notifies `Restart cloudflared` (`handlers/main.yml`), a full restart.
- **What a restart does:** cloudflared stops taking requests and waits for those in progress, up to 30 seconds by default ([run parameters](https://developers.cloudflare.com/tunnel/reference/run-parameters/)). Cloudflare suggests a second replica for less downtime, and says long-lived connections are dropped even then ([configuration file](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/do-more-with-tunnels/local-management/configuration-file/)).
- **`http_status:503`** answers with a status and no page, so it can't serve this.
- **Every playbook run** goes through `AnsibleWork#playbook` (`jobs/runs/ansible_work.rb:124`), which already takes extra variables from the worker.

## Where the state lives

**On the tunnel's instance, in one root-owned file: `/etc/cloudflared/op-works.json`.** It holds the routes the role last applied, each with its instance's name, and the names of the instances in maintenance. cloudflared's configuration is always rendered from it. This file is the truth about what visitors get.

- **Only a maintenance run adds or removes a name,** with one exception, the next point. A services run or a rename keeps who is in maintenance as it is; after a rename, the next run that writes the file writes the new name for the old one.
- **The first route to an instance on a tunnel brings its name along.** When a services run applies a route to an instance that had none in this tunnel's file, and the console has that instance in maintenance, the role adds the name in the same write as the route. Otherwise a second tunnel would show the app of an instance in maintenance. For an instance the file already had a route to, the names stay as they are, so a restored console database still switches nothing.
- **A services run writes the routes,** from main, and keeps the names.
- **An https route that comes or changes while its instance is in maintenance** is remembered there too. Its app's certificate is checked when maintenance is turned off, and the page stays while cloudflared wouldn't take it ([TUNNEL-ORIGIN-CERT](tunnel-origin-cert.md)).
- **The console keeps a copy** in a `maintenances` row per instance: on or off, who, when, and on which tunnels. The worker gives that copy to the role, which uses it only for a first route, or when the file doesn't exist, as after a rebuild of the tunnel's instance.
- **A run from a laptop** keeps the names too, since they are on the instance.

So a run without the console never turns an app back on, and neither does a restored console database, with one exception. A database from before a rename doesn't know of it. If the tunnel's file hasn't taken that rename in yet either, a services run can turn the app back on. [The runbook](../../runbooks/console-setup.md) says what to check first.

**When the two differ, the page says so and asks which is right,** with Turn on and Turn off. `tunnel_read` finds it within five minutes. Nothing is corrected by itself.

| What happens meanwhile | Result |
|---|---|
| A services change, install or Check on the tunnel's instance | Keeps the names. The page stays, and a Check doesn't report it |
| A services change on the app's instance | Doesn't touch the tunnel |
| The hourly plan | Nothing to see: DNS records don't change |
| Someone edits cloudflared's configuration by hand | The next run writes it again from the file, a maintenance run included |
| A route to the instance is added, on a tunnel that routes to it already | It shows the page as soon as it is applied, and Add route says so |
| A route on another tunnel is added, the first there to the instance | The same: the role adds the name with the route, and the page's unit starts before cloudflared restarts. The console's copy gains that tunnel |
| A route is edited to another instance | It follows the new instance |
| The last route goes | Maintenance stays on with no hostnames, and can still be turned off |
| The tunnel is removed | `cloudflare_tunnel_remove.yml` stops the page's unit and deletes it, its page, cloudflared's configuration and the file, so a tunnel installed there again starts with the app. The console's copy for that tunnel ends, with an audit line |
| The app's instance is rebuilt or moved | Stays on: the route has the same name |
| The app's instance is renamed | Stays on, whether or not its DNS name changes, and through a rename that is rejected, stops or leaves the tunnel for later. A switch and a rename that touch the same instance or tunnel wait for each other |
| A new instance takes the old name of a renamed one | It has nothing of the renamed one's page |
| The app's instance is retired | The page stays while a route names it. Retire's dialog says so, and the tunnel's Routes have Turn off |
| A new instance takes a retired one's name | `Runs::InstanceSync` uses the same row again, so the request, once applied, starts a turn off for the name, with an audit line. The new instance never starts in maintenance unseen |
| The tunnel's instance is rebuilt | No file: the role takes the console's copy. The tunnel itself needs TUNNEL-REBUILD |
| The tunnel's instance is moved | Refused while it has the tunnel, as today (`models/move_request.rb:265`) |
| The tunnel's instance reboots | Its hostnames and the page are down meanwhile, then as before: both units start at boot |

## What serves the page

**A small script on Python's standard library, run by its own systemd unit** on the tunnel's instance. Python is there already, since Ansible needs it, so nothing is installed.

- **Rejected:** nginx or Caddy (a package to keep updated for one page), and a socket unit running `cat` (it closes without reading the request, which cloudflared can report as an error of its own).
- **Listens on `127.0.0.1:20250` only.** cloudflared's own metrics use 20241.
- **Answers every path and method with 503** and the same page; HEAD gets no body. It reads and drops a request's body up to a limit, and times out slow clients.
- **Headers:** `Content-Type: text/html; charset=utf-8`, `Cache-Control: no-store`, `Retry-After: 300`, and a `Content-Security-Policy` that allows only the page's own style.
- **The page is one file** with no script, image, font or outside request. It names no instance, console or person.
- **The unit** has the limits of `cloudflared.service.j2`, plus `DynamicUser=yes`, `IPAddressDeny=any`, `IPAddressAllow=localhost`, and low `TasksMax` and `MemoryMax`. The instance's CIS-aligned hardening doesn't change.
- **It runs only while a name is in the file,** and starts at boot then.

For the routes of an instance in maintenance the configuration's `service` becomes `http://127.0.0.1:20250`, without `originServerName`. The other hostnames keep their lines.

## The build

### One new job type, `maintenance`

Parameters: `tenant`, `instance` (the tunnel's), `app` (the instance to switch) and `turn` (`on` or `off`). **Each press is its own run, for one instance and one direction.** Routes on two tunnels make two runs. Runs on one tunnel queue on the `ansible:<instance>` key of the tunnel's instance, and each reads the file when it starts, never at the press. So two apps switched together both end up as asked, and a services change or a reboot of the tunnel's instance is simply waited for.

`ansible/maintenance.yml` never compares with main, and applies nothing from it but the page and its unit. It changes only the name it is about; the routes come from the file.

1. **Read the file.** No route of `app` in it: turning on stops, as there is nothing to switch.
2. **Turning on: start the page,** and check that `127.0.0.1:20250` answers 503 with exactly the page's own content.
3. **Write the file** with the name added or removed, then the configuration rendered from it. Each is replaced whole. Validate it (`cloudflared tunnel ingress validate`).
4. **Restart cloudflared** if it started before the configuration was last written, whether or not this run wrote it.
5. **Wait until `/ready` answers 200,** up to a minute.
6. **If 3, 4 or 5 fails,** put the old file and configuration back, restart, and wait for `/ready` again.
7. **Turning off: stop the page** once no name is left.

### What counts as switched

All of these, read from the instance:

- the name is in the file (or isn't), and the configuration matches;
- **cloudflared started after the configuration was written.** `tunnel_read` already reads `ActiveEnterTimestamp`; it gains the configuration's time. The same second counts as before, so it is restarted once more;
- `/ready` answers 200 and, when on, the page answers with its own content.

`tunnel_read` reports the names, whether each of these holds, and whether the page answers. It never prints the file's other content. A services run follows the same rule in step 4, so one that died before its restart is put right by the next.

| The worker dies after | What is true | The page says |
|---|---|---|
| 1 or 2 | Nothing switched. The page may be running, unused | As before, once `tunnel_read` has looked |
| 3, the file only | The configuration is the old one. The next run of the role finishes the switch | Not known; Turn on, Turn off |
| 3, both | cloudflared still runs the old one. A restart for any reason would switch it | Not known; Turn on, Turn off |
| 4 | The new one is loaded; the tunnel may not be connected yet | Not known, until `tunnel_read` finds it switched |
| 5 | Switched | On or off, once `tunnel_read` has looked |

### When it is offered

- **No route on main, in any tenant, names the instance: nothing shows.** No button and no reason. The server refuses a posted form. Where a route is added, the dialog mentions maintenance, so that is where the owner learns of it.
- **The console's own instance:** "Runs this console: no maintenance". The page would hide the button that turns it off.
- **Instance access isn't set up:** "Set up Instance access first".
- **Nothing else blocks it.** The app's instance may be off or changing: that is what the page is for.
- **Turn off is always offered while maintenance is on,** with or without a route: on the instance, and on the tunnel's Routes, where a retired instance's hostname can be turned off.

### When it fails

| What happened | The page says | Buttons |
|---|---|---|
| The tunnel's instance can't be reached | Didn't turn on: tunnel-1 can't be reached | Retry |
| The route isn't live there yet | Didn't turn on: its route isn't live yet | Retry |
| It waited 15 minutes for its turn, or for the worker | Didn't turn on, or off: it waited too long | Retry |
| A step failed, the old configuration is back **and `/ready` answers again** | Didn't turn on; visitors still get the app. Or didn't turn off; visitors still see the page | Retry |
| A step failed and the tunnel didn't come back | tunnel-1's tunnel is down, and every site on it | Turn on, Turn off |
| One of two tunnels failed | Which hostname still shows the app | Retry |
| It stopped midway, or the tunnel's last read failed or is over 15 minutes old | The console can't tell what visitors see | Turn on, Turn off |
| The file and the console differ | Which says what, and asks which is right | Turn on, Turn off |
| It is on, but the page doesn't answer | The maintenance page isn't answering; visitors get an error | Turn on, Turn off |

Turn on and Turn off are named, never "Retry", wherever it isn't known what visitors see: Retry wouldn't say which way it goes. Choosing what is true already restarts nothing that needn't be, and settles the console's copy.

### Visitors

- **Behind Cloudflare Access,** visitors sign in first, then see the page. A bypass path shows it without signing in. Protection doesn't change.
- **Apps, webhooks and health checks** get a 503 and HTML.
- **Files Cloudflare or a browser cached before** can still be served. `no-store` keeps the page itself from being kept.

### Audit log and Activity

`maintenance.turned_on`, `maintenance.turned_off` and `maintenance.ended` (the tunnel was removed, or a new instance took the name), with who, the instance and its hostnames, beside the run's own entries. The runs are under Other activity.

## Chosen while designing

- Maintenance is in the header beside Reboot, and becomes "Turn off maintenance". Both ask first.
- Without a route nothing shows, rather than a reason in the button's place: the owner said it can only be set with a tunnel, and most instances never have one.
- The badge doesn't count as "Needs attention" on Instances, and nothing reminds the owner that it is on.
- The console's own instance is refused.
- Reboot's dialog, with maintenance on, says what visitors get: the page, when the tunnel is on another instance; Cloudflare's error until it's back, when it is on the same one. For the tunnel's own instance it says that the page goes down too.
- A maintenance run waits for a change running on the tunnel's instance instead of being refused.

## With Reboot

The build comes after INSTANCE-REBOOT, whose mockups are on main. It makes the header's button, reason and status line.

## With TUNNEL-REBUILD

TUNNEL-REBUILD is built first. Without it, a rebuild of the tunnel's instance leaves the tunnel down, so the page can't come back with it. It is one of this issue's blockers.

## Chosen while building

- **`tunnel_state.py` renders cloudflared's configuration,** not a Jinja template, so a services run and a switch can't render it differently. Without maintenance the text is the old template's, byte for byte; a test compares them.
- **The page's unit starts before a name is added, and stops after cloudflared has restarted without it.**
- **A services run restarts cloudflared too when it started before its configuration was written,** so one that was cut off is put right by the next.
- **A read follows every switch at once,** and every services change and install on the tunnel's instance. It settles what a run left unsaid, with the audit line then.
- **The console's copy is on from the press,** so a route applied meanwhile goes to the page. If the switch changes nothing, however its run ended, the copy is off again: a name left there would put the page up at a later first route.
- **After a failed switch the page says what was known before the press,** which may be that the two differ.
- **A press stands for 15 minutes,** as a reboot's, checked by the recovery and by the worker before it begins. One that never turned on leaves the console's copy off. One that never turned off leaves it on, as visitors still see the page.
- **Only a hostname that newly goes to the page needs one that answers,** and turning on. With the page down, an instance can still be taken off it, and a services change goes on.
- **What a tunnel showed isn't said once its last read failed or is over 15 minutes old,** but for an instance that nothing has in maintenance, which shows nothing.
- **A removed tunnel's switches and last read count for nothing** in one installed there later.
- **A switch that runs on a tunnel's instance** also holds back a restore, a PostgreSQL update or maintenance and a volumes run there, as a rebuild does. One that waits doesn't.
- **From a tunnel's Routes, an instance that the tunnel has nothing of any more is refused.**
- **A switch whose job the queue lost** is ended by the every-minute recovery, as a reboot is.
- **Reboot of the tunnel's instance waits for a switch there:** "Reboot after the maintenance switch".
- **Add route's sentence says "the instance",** as the one chosen in the form isn't known to the page. Those in maintenance are named.
- **"See the page" opens the console's own copy** of the page (`public/maintenance-page.html`), as the hostname may be behind a sign-in. A spec holds it equal to the role's.
- **Turning it off for a retired instance** says that visitors get an error, as there is no app.
- **Renames are given to the role as a dated list,** from the console's records, and the file keeps the time of the last one it has taken in. A map from old names to new would be wrong once another instance has an old name. Every services run and every switch gets the list, so the file may have an old name for a while, as after a rename that keeps its DNS name; the console reads it with the same list.
- **A services run from a laptop has no such list.** If a hostname on the page goes to another instance's name on main, it can't tell a rename from an edited route, so it stops and changes nothing: the page stays. The services are applied from the console then. If a laptop's run gave a tunnel its first route to a name used again, Turn on says "its route isn't live yet" until its services are applied from the console.
- **A rename waits, before its merge, for a switch** that is queued or running on the instance or on a tunnel that routes to it. From then on a switch waits for the rename, for the 15 minutes that a press stands. A change's page and the status line say which.
- **An instance can't be renamed to a name that a tunnel still shows the page for,** as for a retired instance of another tenant.
- **How it ended is the run's failure reason** (`not_switched`, `switch_not_known`, `tunnel_down`), so the audit log's `run.finished` says it.

## Text the build changes

Proposed, not approved, and not changed in the mockup pull request. Changed in the build's, for the owner's approval there.

**ADR 0001, a new exception:**

> **Exception: maintenance mode (INSTANCE-MAINTENANCE).** Which instances are in maintenance is kept in a file on the tunnel's instance, with a copy in the console's database, and never in git. Turning it on or off changes cloudflared's configuration there with no commit and no approval. It can only send a hostname that an approved change already routes to one fixed page on that instance, and back. DNS, access rules and Cloudflare are not touched. Lost without the console: who turned it on.

**ADR 0009, a sentence on what runs:**

> What Ansible applies is main's services file and roles, with one thing kept from the instance itself: the names in maintenance, whose hostnames go to the maintenance page. They aren't part of what an approval binds to, since a services change neither adds nor removes one, but for an instance in maintenance that it gives its first route on that tunnel: its name goes in with the route.

**ADR 0003, one job type:** `maintenance` (tenant, instance, app, turn), Ansible limited to the tunnel's instance.

**ADR 0004** doesn't change: no generated file does.

**`docs/requirements.md`, FR-6.8:**

> - An instance can be put in maintenance only while a console tunnel routes to it: its hostnames show a static page with a 503, served on the tunnel's instance. It is a button, with no pull request, and is audited. Services runs never turn the app back on. (Owner, 2026-12-22)
> - All of the instance's hostnames switch together, to one page kept in the repository. It needs a second factor (FR-S.2) and no approval. (Owner, 2026-12-22) It stays on until it is turned off.

CODE-DIALOG's table gains the purpose `change_maintenance`, on the 8 hours.

## Hand test

Not done before the build: no console tunnel exists to do it on. It is for the day the first one does.

On a throwaway tunnel with two hostnames, one behind Cloudflare Access:

1. The page and its 503 reach a browser unchanged through Cloudflare. Its documentation doesn't say so plainly, and a custom error rule on the zone could replace it.
2. How long the other hostname is down on a switch, with and without an open WebSocket.
3. A POST with a large body gets the page, not a 502.
4. After a reboot of the tunnel's instance, the page is back.

## Found on the way

**A rebuild of an instance with a tunnel leaves the tunnel down today:** it isn't refused, and the services install after it doesn't pass the tunnel's credential. Its own issue is TUNNEL-REBUILD.

## Risks

- No app can use it until tunnels are installed through the console.
- Each switch interrupts every hostname on the tunnel. If the tunnel doesn't come back, they all stay down.
- The state can be up to five minutes old when something changed outside a maintenance run.
- Someone can forget that it is on.

## Out of scope

A page per app, a schedule or an end time, letting some visitors through, stopping the app, moving hostnames to a console tunnel, hosting at Cloudflare.

## Acceptance criteria

- [x] The owner has approved the mockups and answered the questions (2026-12-22).
- [x] The built screens match at 1400 and 390 px.
- [ ] The hand test is recorded on the issue.
- [ ] (In specs; the hand test shows it for real.) Every hostname routed to the instance, from any tenant's tunnel, answers 503 with the page, and gets the app again after Turn off.
- [x] Specs cover each row of the "meanwhile" table that a run can change, with a restored console database and a run from a laptop among them.
- [x] A spec covers a route on another tunnel: the first one there to an instance in maintenance never shows the app. Another shows that a route added where the file already had one leaves the names alone, whatever the console says.
- [x] Specs cover the worker killed after each step, two apps turned on together, and one turned on while another is turned off on the same tunnel.
- [x] A maintenance run changes one name, and nothing of main that isn't applied yet.
- [x] On and off are shown only when "What counts as switched" holds; a failure says what visitors see, or that it isn't known.
- [x] An instance with no route shows nothing about maintenance.
- [x] Removing the tunnel leaves no page, unit or file behind.
- [x] The page listens on loopback only. ADR 0001, 0003, 0009 and FR-6.8 say what is above.
