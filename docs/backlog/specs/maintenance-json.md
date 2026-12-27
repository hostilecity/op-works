# MAINTENANCE-JSON: maintenance can answer with JSON and an HTTP code

Implementation details for the GitHub issue with this key. Requirements: FR-6.8, FR-S.2, FR-S.4, FR-S.6. It adds to [INSTANCE-MAINTENANCE](instance-maintenance.md), whose rules stay unless this says otherwise. The inventory is of main at `2675c23b`.

## What the owner said (2026-12-27)

**His words:** "maintenance mode for an instance should also allow me to send JSON (for API endpoints) with customizable http codes".

**Decided earlier, and kept:** the maintenance page can't be edited in the console, and all of an instance's hostnames switch together (2026-12-22).

**The mockups:** "mockups approved, yes to picks" (2026-12-27), to the five picks under [Answered](#answered). The Change button and its dialog were drawn after that, from his answer.

**Out of git:** asked "Keep the maintenance JSON out of git, stored on the tunnel's instance and in the console?", he answered "yes to all 3" (2026-12-27).

Everything else here is design, not his wording.

## Mockups

In `docs/mockups/console/`: `maintenance-json.html` (the dialog, the page chosen as now), `maintenance-json-chosen.html` (JSON chosen), `maintenance-json-refused.html` (a code and JSON refused), `maintenance-json-on.html` (on), `maintenance-json-see.html` (what is sent), `maintenance-json-change.html` (changing it while on).

## Answered

By the owner, 2026-12-27:

1. **One choice for the whole instance,** not per hostname.
2. **The codes are 200 and most of 400 to 599.** Not 502 or 504, as Cloudflare [puts its own page in place of them](https://developers.cloudflare.com/support/troubleshooting/http-status-codes/cloudflare-5xx-errors/error-502-504/). No redirects.
3. **The last JSON is remembered** for next time.
4. **It can be changed while maintenance is on,** with a Change button.
5. **Browser apps on other hostnames may read it** (CORS).

## Chosen while designing

Not put to the owner:

- **The `Accept` header isn't looked at.** Many API clients send `*/*` or nothing, so they would get the page.
- **`Retry-After` goes with 503 and 429,** at 5 minutes as for the page, and with no other code.
- **520 to 530 are refused too,** as they are Cloudflare's own errors.
- **The JSON is at most 4 KB.**
- **The page stays the default choice** each time maintenance is turned on, with the last JSON filled in behind the other.
- **CORS is for JSON only:** `Access-Control-Allow-Origin: *`, and a browser's preflight (OPTIONS with `Access-Control-Request-Method`) is answered 204, allowing the method and headers it asks for. A browser app that sends cookies with its calls still can't read it.
- **A change while on needs the same second factor** as turning on. Other sites don't drop, as the tunnel doesn't restart.

## The screens

- **Turn on** asks what visitors get: Maintenance page (chosen) or JSON. JSON shows the HTTP code, filled with 503, and the JSON.
- **A Change is refused once maintenance is off,** or being turned off: a form left open never turns it on again.
- **Refused** at the field, with everything typed kept: a code that isn't allowed; JSON that is empty, invalid (with the line where reading it stopped) or over 4 KB. For 502, 504 and 520 to 530 the message says "Cloudflare would replace this code: use 503". Nothing is queued and no second factor is asked for.
- **While on,** the status line says "get JSON with code 503", and "See the JSON" shows it as text, never as HTML. **Change** beside it, or beside "See the page", opens the same choice with what is sent now.
- **Other places that name the maintenance page** say what is sent: the dialogs for Reboot, Stop, Retire and Add route.

## Where the answer lives

| Where | What | Used for |
|---|---|---|
| `/etc/cloudflared/op-works.json` on the tunnel's instance (root, 0600) | Beside the names in maintenance, `answers`: name to `{ code, body }`. A name without one gets the page | The truth |
| `/etc/op-works-maintenance/answers.json` there (0644) | Hostname to code and body, written from the file above, never read back | The page's server |
| The console's `maintenances` row | The answer asked for | The dialog, a tunnel's first route to the instance, a rebuilt tunnel |

- **A services run keeps the answers,** as it keeps the names. It takes the console's copy only where it takes the console's names today: no file yet, or a first route on that tunnel.
- **A rename moves the answer with the name** (`with_renames`). A new instance that takes a retired one's name starts with none, remembered JSON included.
- **A route added** to an instance in maintenance gets that instance's answer.
- **A failed switch puts the old answers back** with the old file and configuration.
- **Turning off** removes the answer from the instance. The console keeps it for next time.
- **An older role:** `tunnel_state.py` rebuilds the file from the keys it knows, so an older one would drop the answers and show the page. The file therefore becomes `version: 2` while it has an answer, and an older role stops, changing nothing. Without one it stays version 1. A console switch brings main's script with it, so this is for a run from an old checkout, or for main and the console rolled back together. Visitors then keep getting the JSON, and nothing can be switched or applied on that tunnel until the newer version is back: turn JSON off before rolling back. A console rolled back alone still runs main's script: it keeps the JSON, turns maintenance off, and only calls it the page.

## What serves it

`maintenance_page.py`, on `127.0.0.1:20250` as now, reading `answers.json` at each request, so a change restarts nothing.

- **Told apart by `Host`,** compared in lower case without its port. No `Host`, two of them, an unknown one, or a file that can't be read: the page with 503. An answer never goes to another instance's hostname.
- **JSON for every path and method,** with the code, `Content-Type: application/json`, `Cache-Control: no-store`, `X-Content-Type-Options: nosniff` and the right length. HEAD gets the same without a body. Preflights and CORS are as above.
- **The page's answer doesn't change** by a byte.
- **Behind Cloudflare Access,** a client that isn't signed in gets Cloudflare's sign-in, not the JSON, unless its path is bypassed.

## It is data

- **Valid JSON in UTF-8, up to 4 KB,** any JSON value, without `NaN` or `Infinity`. Checked in the console, and again by `tunnel_state.py` with the code. Sent exactly as typed, never reformatted.
- **Never in `config.yml`, a unit, a shell command or a template.** Today the playbook's values go into the script's command line, and Ansible evaluates double curly brackets in the values it is given. So the body goes to the playbook in base64, and only Python decodes it.
- **No secrets:** anyone can read it, and the dialog says so. It isn't masked in the run or the audit log.

## The switch

The answer is kept with the run at the press (`runs.maintenance`), not in its parameters: a later edit never changes a queued switch.

1. Start the server, and write `answers.json`. A hostname that leaves maintenance keeps its answer there until cloudflared has let go of it, so nobody gets the page in between.
2. **Ask `127.0.0.1:20250` with each of the instance's hostnames as `Host`,** and compare code, type and body, byte for byte. `page_answers()` checks only the page and its 503 today. Another answer: put back, nothing switched.
3. Write the file. Change the configuration and restart cloudflared, as today. Skipped when only the answer changed.
4. Wait for `/ready`. `tunnel_state.py read`, after every switch and every 5 minutes, asks for each hostname again.

It counts as on only if all of that holds. `tunnel_read` reports, for each name, whether its answer comes back, and a digest of code and body, never the body. Where either isn't what the console has, the page says "Visitors don't get what is set here for maintenance", with Change and Turn off. These checks stop at the instance: that Cloudflare passes the answer on is for the hand test.

The audit log's `maintenance.turned_on` gains the page or JSON, its code and its body. A change while on is `maintenance.changed`.

## Text the build changes

In the build's pull request. The owner approved keeping the JSON out of git on 2026-12-27; the wording is the build's.

**ADR 0001, the maintenance exception,** gains:

> That server on the tunnel's instance sends one fixed page, or JSON and an HTTP code typed in the console. The JSON is public data of at most 4 KB. It is kept with the names, on that instance and in the console's database, never in git, and it is never run or put into a configuration. Lost without the console: the JSON last used, once maintenance is off.

**ADR 0003,** the job `maintenance` also changes what visitors get while it is on. **ADR 0009:** what is kept from the instance is the names in maintenance and their JSON.

**FR-6.8** gains what the owner answered.

## Hand test

Only the owner's real tunnel can show these. Use an instance whose app may be down for ten minutes, on a tunnel with a second hostname. `api.example.net` is its hostname, and `site.example.net` the second one.

1. **The JSON arrives.** Turn maintenance on with JSON and code 503, then run `curl -i https://api.example.net/any/path`. It shows `503`, `content-type: application/json`, `retry-after: 300` and the JSON as typed. If the page comes instead, the public hostname didn't reach the server. [cloudflared's source](https://github.com/cloudflare/cloudflared/blob/master/ingress/origin_proxy.go) leaves it as it is while `httpHostHeader` isn't set.
2. **Other codes arrive too.** Press Change and use 200, then 404, 429 and 500, with the same `curl` after each. A [custom error rule](https://developers.cloudflare.com/rules/custom-errors/) on the zone could replace 400 and above.
3. **Changing it interrupts nobody.** While pressing Change, run `while sleep 1; do curl -so /dev/null -w '%{http_code}\n' https://site.example.net; done`. Its code never changes.
4. **A browser app can read it.** On any other site, in the browser's console: `fetch("https://api.example.net/", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" }).then(async (r) => console.log(r.status, await r.json()))`. It prints the code and the JSON. Behind Cloudflare Access it fails, as the sign-in comes first.
5. **It survives a services run and a reboot.** Apply the services of the tunnel's instance, then reboot it. After each, the first `curl` shows the JSON.
6. **The app comes back.** Turn maintenance off: the first `curl` gets the app.

## Out of scope

Editing the page, an answer per path or method, other headers, other content types, a list of saved answers, placeholders in the JSON.

## Acceptance criteria

- [x] The owner has approved the mockups and answered the questions (2026-12-27).
- [x] The built screens match at 1400 and 390 px. The page is still the default, and its answer is unchanged.
- [x] Specs refuse each code and body above, in the console and on the instance, and keep what was typed.
- [x] Specs show two instances on one tunnel each with its own answer, and an unknown or missing `Host` getting the page.
- [x] A body with double curly brackets, quotes, `$( )`, `</script>` and non-ASCII text arrives byte for byte, and none of it is in `config.yml`, or in a command line but as base64.
- [x] Specs show a services run, a rename, a first route and a rebuilt tunnel keeping the answer, a failed switch putting the old one back, and an older role stopping.
- [x] On is shown only when each hostname's own answer comes back.
- [ ] The hand test is recorded on the issue. The ADRs and FR-6.8 have their text.
