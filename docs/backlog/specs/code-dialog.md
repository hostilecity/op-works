# CODE-DIALOG: one dialog for the authenticator code, and one code for the working session

Implementation details for the GitHub issue with this key. Requirements: FR-S.2, FR-S.3, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21). The inventory is of main at `9f3db56`; paths are under `console/app/` unless they say otherwise.

## What the owner said and agreed to (2026-12-22)

**His words:** "I'd like to clean up the UI/UX for entering an authenticator code. perhaps it should just open a modal on submit if there isnt an active authentication session. this way the form field isnt polluting the views and is consistently rendered for every interaction."

**Proposed by the coordinator, and agreed to** with "i like your suggestions, i definitely dont want to abandon it!":

1. **No code box in pages or forms.** One shared dialog opens when an action needs a code. It names the action, sends itself on the sixth digit, and a phone can fill the code in. A wrong code shows in the dialog; everything filled in behind it is kept.
2. **One accepted code lasts for the working session: 8 hours.** Looking around never asks.
3. **A new code is always asked for:** deleting a volume, replacing a database, removing Cloudflare Access protection, changing an integration, and changing the authenticator (new phone, new recovery codes).
4. **Typed names stay** where they are today.

**Not approved yet:** the mockups, and every answer under [Questions for the owner](#questions-for-the-owner). Where this spec needs an answer it uses the suggested one and says "suggested". The build starts once he has approved the mockups and answered.

## Mockups

In `docs/mockups/console/`: `code-waiting.html` (a waiting change without the box), `code-dialog.html` (the dialog over it), `code-dialog-wrong.html` (a wrong code over a filled form), `code-dialog-over-dialog.html` (over Delete volume), `code-dialog-states.html` (every state, and the pages without JavaScript), `code-secrets.html` (Service secrets before and after, with Remove's question).

## How it works today

### The check

- `services/second_factors.rb:8` sets `STEP_UP_WINDOW` to 5 minutes, fixed from the last accepted code and kept per session (`operator_sessions.second_factor_passed_at`). Using it doesn't extend it.
- `controllers/concerns/second_factor_required.rb`: `require_second_factor` is a `before_action`. `fresh: true` ignores the window. A refusal renders `second_factors/refused` with 403, or 429 when locked; moving phones and new recovery codes answer 422 for a wrong code (`second_factors_controller.rb:107`).
- `services/second_factors/step_up.rb` decides under the factor's row lock. A 6-digit code works once, one 30-second step either side. 5 wrong or reused codes in 15 minutes, per operator, lock everything for 15 minutes, **open window included**. A post with no code isn't a wrong code: it isn't counted or recorded.
- Every accepted code opens the window, whatever it was for, a recovery code and the first code of a new authenticator included.
- `replacement_approved?` (`second_factors.rb:75`) reuses `STEP_UP_WINDOW` for how long an approved move to a new phone may be finished.

### Every action that asks

| Purpose | Declared in | Asks today | The box is in | From now on (suggested where not agreed) |
|---|---|---|---|---|
| `approve` | `change_requests_controller.rb:20` (not a move's tidy change) | Always | `change_requests/_approve.html.erb:15` | By [what the change does](#when-an-approval-needs-a-new-code) |
| `delete_volume` | `disks_controller.rb:14` | Always | `disks/_volume_change.html.erb:37`, a dialog | 8 hours to request; **always** to approve |
| `replace_database` | `instances_controller.rb:15` | Always | `instances/_postgres_dialogs.html.erb:122`, a dialog | **Always** |
| `remove_access_protection` | `access_control_controller.rb:14` (a hostname, or a list's last address) | Always | `instances/_access_control_dialogs.html.erb:67` and `:134`, dialogs | 8 hours to request; **always** to approve |
| `change_integration` | `integrations_controller.rb:6` and `:8` | GitHub App always, the others by the window | `integrations/edit.html.erb:70` | **Always**, every integration |
| `replace_second_factor` | `second_factors_controller.rb:34` | Always | `second_factors/setup.html.erb:12` | **Always** |
| `replace_recovery_codes` | `second_factors_controller.rb:72` | Always | `second_factors/new_recovery_codes.html.erb:7` | **Always** |
| `skip_rebuild_backup` | `instances_controller.rb:17` | Always | `instances/_rebuild_dialog.html.erb:44`, a dialog | 8 hours to request; **always** to approve |
| `resume_move` | `change_requests_controller.rb:21` | Always | `change_requests/_move_ways.html.erb:13` | 8 hours |
| `abandon_move` | `change_requests_controller.rb:23` | Always | `change_requests/_move_ways.html.erb:23` | 8 hours |
| `upgrade_postgres` | `postgres_controller.rb:8` | Always | `instances/_postgres_dialogs.html.erb:201`, a dialog | 8 hours |
| `promote_image` | `images_controller.rb:7` | Always | `images/show.html.erb:53` | 8 hours |
| `change_service_secret` | `service_secrets_controller.rb:5` | By the window | `service_secrets/index.html.erb:30` (every row) and `:53` | 8 hours |
| `change_host_capacity` | `sizes_controller.rb:5` | By the window | `sizes/show.html.erb:26` | 8 hours |

Two boxes would stay, as exceptions to point 1 (question 6): the scan step of `second_factors/setup.html.erb`, which proves the new phone was set up and approves nothing, and the page shown without JavaScript.

**A fault this removes:** `images/show.html.erb:53` draws the box without `ask: true` though the controller always asks. Within 5 minutes of a code the page says none is needed, shows no box, and the post is refused.

### What surrounds it

- **Refusals of its own:** `second_factors_controller.rb:105` and `disks_controller.rb:101` override `second_factor_refused` to show their form again. Everything else gets the refused page, **which has no box**: it says to go back and type a code. Without the boxes that would leave no way on without JavaScript.
- **Checks before the code**, so a slip doesn't spend one: the typed name (`access_control_controller.rb:12-13`, `disks_controller.rb:13`, `instances_controller.rb:14`, `change_requests_controller.rb:22`), the power-off tick and a move's or a legacy tenant's own refusals (`change_requests_controller.rb:18-19`). A changed plan, a volume in use and a rebuild whose losses weren't confirmed aren't among them: they are found after the code (`change_requests_controller.rb:28-33`).
- **An approval's plan:** the form posts `plan_hash`; `ChangeRequest#approve!` (`models/change_request.rb:500`) compares it under the row lock and records the fingerprint and commits it approved.
- **Forms** that take typing post outside Turbo (`data-turbo="false"`), since Turbo reloads after a deploy and loses the answer; `javascript/application.js` stops their double submits.
- **Dialogs** are drawn open by the server; `drawer_controller.js` makes them modal, closes on Escape or a click outside, and gives focus back.
- **Live pages** refresh by morphing (Overview, Activity, Instances, an instance, Images). A change's page doesn't while it waits for approval (`models/change_page.rb:33`).
- **Sessions** end after 2 hours idle or 12 hours, or on sign-out, in the server's records (`console/config/initializers/session_store.rb`, `models/operator_session.rb`). Any request counts as activity. **A live page's own refreshes do too:** Overview and Activity refresh when any run starts. Runner and tunnel reads start every 5 minutes and plans every hour (`console/config/recurring.yml`), so either page left open never goes idle.
- **Audit log:** every code typed is an entry with its purpose, method and when the window ends, or why it was refused; locks, recovery codes, set up, replacement and reset have their own. An action done inside the window leaves no second-factor entry.
- **A blank credential means "keep the saved one"** on an integration (`models/integration.rb`, `change!`), so one lost on the way would look like a save that worked.
- **Values that can't be shown again:** a service secret, and an integration's credential, the GitHub App's key included (a text area, not a file). No gated form uploads a file.
- **A recovery code is 10 characters**, shown as two groups of five. 16 is only the box's limit.

## The build

### The server decides, in the action's own request

One post still checks the code and does the action. There is no "is a code needed?" address and no separate "check this code" one.

1. Whether a new code is needed is decided on the server. For an action done at once, its purpose says: one list beside `PURPOSES`, in place of each controller's `fresh:`; a purpose on neither list stops the app at boot. For an approval, [the change says](#when-an-approval-needs-a-new-code).
2. The form's script posts the form as it is, **without a code**, to the form's own action, with a header saying a script is asking.
3. The checks that run before the code today still run first. The plan fingerprint, a volume in use and a rebuild's unconfirmed losses join them, so none of these spends a code. `approve!` checks them again under its lock.
4. If a code is needed, the server answers 403 (429 when locked) with the status, tries left or lock time, and **the action's words from its own records**. Nothing was done.
5. The dialog opens with those words. The code goes with the same form to the same action. Each answer is a new decision.
6. If no code is needed, step 2 already did the action.

So there is no race: a page never decides that a code isn't needed, and 8 hours ending between page and post just opens the dialog. A code is never sent before the action it is for is known. The script always asks first, even for an action that always needs a code: one path.

The header changes only the form of the answer, never the check. A forged post without it gets the refused page.

### When an approval needs a new code

Suggested (question 1). The damage happens at the approval, so that is where the new code is asked for. Requesting uses the 8 hours. The change decides, from its own records and its plan, never from the page or the request.

**It can lose data:**

| What | How the server knows |
|---|---|
| Deletes a volume | Kind `volume_delete`, or the plan deletes a volume's disk |
| Retires an instance | Kind `retire`, or the plan deletes an instance |
| Rebuilds without a backup | Kind `rebuild`, unless the change is tied to a backup run that succeeded (`ChangeRequest#rebuild_backup`). An instance with no backup policy counts as without. So does one that also loses something PostgreSQL's backup doesn't hold (`rebuild_data_lost`) |
| Turns backups off, or cuts them back | The services file it writes, against main's: `backup_agent` gone (method None, or PostgreSQL removed), a database no longer in it, or fewer full backups kept |

**It opens access:**

| What | How the server knows |
|---|---|
| Removes protection | An access-control file it writes or deletes loses a hostname main has. This covers a list's last address, and a retire |
| Adds a bypass path, any path | The same file has a path main's doesn't |
| Lets more people in | A list gains an address, or a hostname's new list has an address its old one hasn't, comparing the addresses as they are at approval. An unfinished save of a list always counts |
| Adds a way round | A tunnel route is added or changed so that a hostname without protection reaches an instance and port that a protected hostname's route reaches. If a protected hostname has no route the console knows, every port of its instance counts |
| Opens a port to the internet | The tenant's rules it writes have an internet target main's don't |

- **Anything else uses the 8 hours:** create, resize, grow, add or attach a volume, move, other access rules, other services, a tenant's own changes.
- **It goes by the files written, not only the kind**, so a new way to write the same file is covered.
- **It fails closed.** The worker stores the answer in the same update as the plan's fingerprint (`waiting_on!`), for that plan only. No stored answer, a kind or a file it doesn't know, a plan with a delete or replace no rule names, or main's state that can't be read: the approval asks. A new kind without a rule fails a spec.
- **Checked again at approval**, before the code and under `approve!`'s lock, since main or a list may have changed. Either answer asking is enough. Once a change asks, it asks for good, a change already merged included. If it starts to need a code between the two checks, nothing is approved and the dialog opens.
- **A list no hostname uses** is saved at once and asks for nothing, as today: it opens nothing. The change that later gives it to a hostname compares the addresses then.
- **Resume** of a stopped move goes on with a change already approved, and uses the 8 hours.

**Done at once, with no change to approve.** Always a new code, on the action itself: replacing a database, changing an integration, and changing the authenticator. The 8 hours: resuming or abandoning a move, changing a service secret, upgrading PostgreSQL, promoting an image, and the host's capacity.

**What it can't see:** the same app answering on another port, or through another program on the instance.

### Answers to the script

| Answer | What the script does |
|---|---|
| A refusal of the code | Shows it in the dialog |
| A redirect, sent as its address in the body, since a script can't read one | Empties the form's secret fields, then goes there with a full load (`location.assign`), never `Turbo.visit`. The notice stays in the session for that page. If only the part after `#` differs, it reloads |
| A page: a refused form (422), or the new recovery codes | Draws it in place of this one, with its title and its "don't keep in Turbo's cache" mark |
| The session ended | Says "Nothing was done. Reload and sign in again." in the dialog, with the form still there |
| No answer, or one that isn't the console's | "No answer" in the dialog. Never sent again by itself: it may have gone through |

**A session ends in two ways, and both get that one answer.** Idle or 12 hours: `require_operator!` finds it. Signed out in another tab, or signed in again there: the cookie's contents are new, so the CSRF check fails first, before `require_operator!`, and today answers with a plain 422 page. `ApplicationController` handles both for requests with the header, and turns redirects into addresses for them only.

**Secrets don't stay behind.** Turbo's snapshots empty only password fields, and the GitHub App key, JSON and SSH keys are text areas. So pages with a secret field are kept out of Turbo's cache (`turbo_exempts_page_from_cache`), and the script empties those fields after a success.

### What stays true

- **Exact plan.** Both posts carry the fingerprint the page was drawn with, from the page, never from the dialog. If the plan changes while the dialog is open, the approval is refused with "Something changed since you opened this page". The page doesn't refresh under the dialog, as today.
- **CSRF.** The form's own token goes with both posts. A missing or wrong one is refused before anything else, code included.
- **The lock.** Unchanged, and it still holds inside the 8 hours. The dialog then shows the time and no field.
- **Replay.** A code still works once.
- **Rows and transactions.** Moving phones and new recovery codes keep the check and what it allows under one lock (`with_factor_locked`).
- **No caching or logging.** Refusals are `no-store`; the code's parameter is already filtered from logs. The script keeps the code only until it is sent.

### Two times that must not follow the 8 hours

- **Finishing a move to a new phone** keeps its own 5 minutes. It shares today's constant, so changing that alone would leave a move open all day.
- **Codes accepted before the deploy** were accepted for 5 minutes. The end of the 8 hours goes in a new column, which the new release alone reads, and which ends with the session, a replacement or a reset. Clearing the old column wouldn't do: the old release still serves, and writes it, while the migration runs.

### The dialog

- One `<dialog>` in the layout, outside every form and page dialog, kept across Turbo's renders. Opened with `showModal()`, it sits above an open dialog. Escape, Cancel or a click outside closes only it.
- While it is open, live refreshes wait, so nothing behind it is redrawn.
- **One post at a time.** During the first, without a code, the pressed button shows it is busy and can't be pressed again. While a code is checked, the field is read-only and Cancel, Close, Escape and "Use a recovery code" are off until the answer comes: closing then would hide whether it was done. The same rejected code isn't sent again by itself.
- **6 digits:** spaces are ignored; `inputmode="numeric"`, `autocomplete="one-time-code"`. A pasted, filled or typed sixth digit sends it, and so does Enter.
- **Recovery code:** its own field behind "Use a recovery code", with a Continue button and no automatic send; `autocomplete="off"`. After it is accepted, the next page says how many are left.
- **Password managers:** the field is a plain text field, never `type="password"`, in a form of its own, so a code isn't offered for saving and a secret behind it isn't taken for a sign-in.
- **No authenticator:** Set one up opens in a new tab. The code that turns it on counts as accepted, as today, so pressing the button again goes through.
- **Phone:** near the top, above the keyboard, with a field of at least 16 px text so the page doesn't zoom.

**Accessibility.** The title is the dialog's name, so the action is read first. Focus goes to the field, and back to the button that was pressed. "Six digits. Sent as soon as the sixth is typed" is read with the field. Errors are `role="alert"`, tied to the field with `aria-describedby` and `aria-invalid`; "Checking" is `role="status"`. The page behind is inert.

### Without JavaScript

Buttons post as plain forms. If a code is needed, the refused page answers, now with the action's words and a box (`code-dialog-states.html#no-script`). The same page answers when the script failed to load.

- **It carries back only the fields its action lists**, as hidden fields, the plan fingerprint included. Never a secret, the code or the CSRF token: the page has its own token. A field that isn't listed is left out, and a spec compares each form with its list.
- **If a secret was posted, it must be typed again** (`#no-script-secret`): the field is there, required, with "Type the credential again". The page also says a secret was given, so the server refuses a blank one instead of keeping the saved one. If none was posted, there is no field and the saved one is kept, as meant.

### The words

Each action supplies its own, after "Enter your code to": "approve Grow volume data on db-1", "request deleting volume data from web-old", "delete volume logs on db-1" (its approval), "replace database app on db-1", "save the secret DB_PASSWORD", "change vSphere", "make new recovery codes", "move to a new phone". Lines that explain the code on pages go (`integrations/edit.html.erb:67`, `sizes/show.html.erb:28`, the "fresh code" in `_access_control_dialogs.html.erb:99`).

## What gets weaker, and what still holds

**Weaker.** Today a stolen cookie or an unlocked computer can approve nothing. From now on, for up to 8 hours after a code, whoever has that session can approve changes, and open one and approve it. Typed names don't stop them, since the name is on the page. ADR 0006 says a stolen cookie can't approve; that stops being true.

**The agreed list alone can be got round.** If only an action named "delete a volume" or "remove protection" asked for a new code, the same harm could be done inside the 8 hours another way:

- **Protection:** a bypass path such as `/admin*` or `/api*` (`services/generated/access_control_file.rb:20` refuses only the whole site).
- An address added to a list in use, or a hostname given another list (`access_control#list`, `#policy`).
- A second hostname, without protection, routed to the same port (`TunnelRoute`, add or edit).
- Retiring the instance, which deletes its protection file too (`AccessControl#retire_files`).
- **Data:** retiring or rebuilding an instance whose database is on its system disk.
- Setting backups to None, then rebuilding: `skip_rebuild_backup` applies only while a policy is on. An instance with no policy is never asked.
- **A deletion already requested:** approving it is what erases the volume.

Question 1's rule closes each of these. If the owner prefers the list alone, this section and the texts below must say that they stay open.

**Still weaker with the rule.** That session can create, resize, move and rebuild with a backup, change access between tenants, install and change services, which run on your instances, upgrade PostgreSQL, promote an image, and change or remove a service secret. It can cause downtime. It can request a deletion that waits for you to approve. Two hours idle doesn't end it while Overview or Activity is open, unless question 2's suggestion is taken.

**Still holds.**

- With the rule, whatever it names needs the phone at the approval, and so do replacing a database, changing an integration's credential and changing the authenticator.
- A volume survives its instance being retired or rebuilt (ADR 0017).
- A saved credential is never shown.
- Another device or browser needs its own code. Sign-out ends the session at once, in the server's records.
- An approval binds to the plan shown, applies only from main, and is in the audit log.
- Cloudflare Access and the Google allowlist are in front; the cookie is HTTP-only, secure and `SameSite=Lax`.

## Text the build changes

**Proposed, not accepted.** It assumes the suggested answers. The build fills in each `<date>` with the day the owner answers, and changes the words if he answers otherwise. Nothing here is changed in the mockup pull request.

**`docs/requirements.md`, FR-S.2.** "An approval needs a fresh second factor (TOTP) on the server, as in fleet-cmdb. (DEC-06)" becomes:

> - An approval needs a second factor (TOTP, or a recovery code), checked on the server. One accepted code lasts for the working session: 8 hours. (DEC-06; owner, 2026-12-22) It counts for that signed-in session only, and ends with it. (Owner, `<date>`)
> - A fresh second factor is a new code given for that action. It is always needed to replace a database, change an integration, or change the authenticator (a new phone, new recovery codes). (Owner, 2026-12-22)
> - Approving a change always needs a fresh one if the change can lose data (deletes a volume, retires an instance, rebuilds one without a backup, turns backups off or cuts them back) or opens access (removes Cloudflare Access protection, adds a bypass path, lets more people in, adds a hostname without protection to a port a protected one serves, opens a port to the internet). The server decides from the change and its plan; one it can't classify needs it too. (Owner, `<date>`)
> - The console asks for a code in one dialog, when an action needs it. Pages and forms have no code box (owner, 2026-12-22), but for setting up a new authenticator and without JavaScript (owner, `<date>`).

**The same file, other lines:**

| Line | Today | Becomes |
|---|---|---|
| FR-6.3, a grant | "approval with a fresh second factor" | "approval with a second factor (FR-S.2)" |
| FR-6.9, saving a list | "approved with a fresh second factor" | "approved with a second factor, a fresh one if it lets more people in (FR-S.2)" |
| FR-6.9, removing protection or a list's last address | "needs the name typed and a fresh second factor" | "needs the name typed, and a fresh second factor at its approval" |
| The PostgreSQL minor upgrade | "with a fresh second factor" | "with a second factor (FR-S.2)" |
| Deleting a volume | "with its name typed and a fresh second factor" | "with its name typed, and a fresh second factor at its approval" |
| A rebuild without its backup | "skipping it takes a fresh second factor and is audited" | "a rebuild without one takes a fresh second factor at its approval, and skipping it is audited" |

Replacing a database keeps its words.

**`docs/decisions/0006-operator-authentication.md`.** In the Decision, "Every approval (FR-S.2) needs a TOTP code checked on the server, with recovery codes and a documented console reset for a lost authenticator." becomes:

> - Every approval (FR-S.2) needs a second factor checked on the server: a TOTP code or a recovery code, with a documented console reset for a lost authenticator. One accepted code lasts for the working session, 8 hours. What FR-S.2 lists as needing a fresh second factor always needs a new code. (Amended `<date>`; before, every approval needed its own code.)

In the Consequences, "An approval cannot be scripted from a stolen session cookie without the authenticator." becomes:

> - For up to 8 hours after a code, a stolen or unlocked session can approve changes without the authenticator, except those FR-S.2 lists as needing a fresh second factor. It ends with the session.

**Other files:**

- ADRs 0001, 0003, 0016, 0017 and 0025, where they say "fresh second factor" of an approval, a request to delete or to skip a backup, or the minor upgrade, and ADR 0023's Resume (its line 166, "a second factor like any apply"): one line each, "Amended by ADR 0006 (`<date>`): see FR-S.2 for when a new code is needed."
- `docs/backlog/specs/cloudflare-access-service.md:47`, which says removing protection asks twice.
- `docs/runbooks/console-setup.md:187`, the upgrade's "fresh authenticator code".
- `console/README.md`'s section on the second factor, comments that say "5-minute" or "fresh", and Q6 in the mockups index.

## Tests

- Each purpose in the table: refused without a code and nothing done, with the header and without; inside and outside the 8 hours; a purpose on neither list fails.
- Each row of the two approval tables asks inside the 8 hours, by each way to it, and its harmless neighbour doesn't. Every change kind has a rule. An unknown file, a missing answer, an answer for another plan, a plan with an unexpected delete, and a merged change that waits again: each asks. A list that gains an address between plan and approval asks.
- 8 hours ending between page and post; another session of the same operator; a replacement or reset; a lock inside the 8 hours; the 5 minutes to finish moving phones; a code accepted by the old release doesn't count.
- **Both endings of a session**, idle or 12 hours, and signed out in another tab: the same answer, nothing done, the form kept.
- A plan that changes before the first post (no code asked for), and between the first and second (refused, nothing approved). The same for a volume in use and a rebuild's losses.
- The action's words come from the server's records, not the request.
- A secret is in no refusal, page or log line. In a browser, a **text area** secret isn't there after a success and Back, or in Turbo's cache.
- Without JavaScript: each form carries only its listed fields; a posted credential must be typed again, and a blank one is refused, not taken as "keep the saved one".
- In a browser: a wrong code keeps the form, a secret included; over a dialog, Escape closes one; focus in and back; a filled-in code sends once; a double press does it once; nothing closes while checking; a live refresh while the dialog is open; an address that differs only after `#`; new recovery codes shown once and not kept by Back.

## Questions for the owner

1. **When should approving a change always need a new code, even within the 8 hours?** Suggested: when it can lose data or opens access.
   - **Loses data:** deletes a volume, retires an instance, rebuilds without a backup, or turns backups off or cuts them back.
   - **Opens access:** removes protection, adds a path that skips it, lets more people in, adds an unprotected hostname to a protected app's port, or opens a port to the internet.
   - Everything else uses the 8 hours. Asking to delete does too, so the new code comes once, at the approval. A change the console can't judge asks.
2. **What ends the 8 hours?** Suggested: 8 hours after your last code, signing out, 12 hours signed in, or 2 hours without you doing anything. A page left open refreshes itself and counts as you today; it would stop counting. Each device needs its own code.
3. **Show how long is left?** Suggested: only on Your account, with an "Ask again now" button.
4. **Within the 8 hours some buttons act on one press: Remove on a service secret, Promote, Resume, Save totals. Is that fine?** Suggested: yes, except Remove, which asks "Remove DB_PASSWORD?" first.
5. **Should the audit log show which code an action rested on?** Suggested: yes. Today it says nothing when no new code was typed.
6. **May two places keep a code box?** Suggested: yes. Setting up a new phone, to check that it works, and the page shown when JavaScript is off.
