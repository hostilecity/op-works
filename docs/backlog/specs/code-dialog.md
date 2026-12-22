# CODE-DIALOG: one dialog for the authenticator code, and one code for the working session

Implementation details for the GitHub issue with this key. Requirements: FR-S.2, FR-S.3, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21). The inventory is of main at `9f3db56`; paths are under `console/app/` unless they say otherwise.

## Owner decisions (owner, 2026-12-22)

"I'd like to clean up the UI/UX for entering an authenticator code. perhaps it should just open a modal on submit if there isnt an active authentication session. this way the form field isnt polluting the views and is consistently rendered for every interaction."

1. **No code box in pages or forms.** Pressing an action's button opens one shared dialog when a code is needed. It names the action, sends itself on the sixth digit, and a phone can fill the code in. A wrong code shows in the dialog; everything filled in behind it is kept.
2. **One accepted code lasts for the working session: 8 hours.** Looking around never asks.
3. **A new code is always asked for:** deleting a volume, replacing a database, removing Cloudflare Access protection, changing an integration, and changing the authenticator (new phone, new recovery codes).
4. **Typed names stay** where they are today.

Nothing else is decided: see [Questions for the owner](#questions-for-the-owner). The build starts once the owner has approved the mockups and answered them.

## Mockups

In `docs/mockups/console/`: `code-waiting.html` (a waiting change without the box), `code-dialog.html` (the dialog over it), `code-dialog-wrong.html` (a wrong code over a filled form), `code-dialog-over-dialog.html` (over Delete volume), `code-dialog-states.html` (every state, and the page without JavaScript), `code-secrets.html` (Service secrets before and after).

## How it works today

### The check

- `services/second_factors.rb:9` sets `STEP_UP_WINDOW` to 5 minutes, fixed from the last accepted code and kept per session (`operator_sessions.second_factor_passed_at`). Using it doesn't extend it.
- `controllers/concerns/second_factor_required.rb`: `require_second_factor` is a `before_action`. `fresh: true` ignores the window. A refusal renders `second_factors/refused` with 403, or 429 when locked.
- `services/second_factors/step_up.rb` decides under the factor's row lock. A 6-digit code works once, one 30-second step either side. 5 wrong or reused codes in 15 minutes, per operator, lock everything for 15 minutes, **open window included**. A post with no code isn't a wrong code: it isn't counted or recorded.
- Every accepted code opens the window, whatever it was for, a recovery code and the first code of a new authenticator included.
- `replacement_approved?` (`second_factors.rb:75`) reuses `STEP_UP_WINDOW` for how long an approved move to a new phone may be finished.

### Every action that asks

| Purpose | Declared in | Asks today | The box is in | From now on |
|---|---|---|---|---|
| `approve` | `change_requests_controller.rb:20` (not a move's tidy change) | Always | `change_requests/_approve.html.erb:15` | 8 hours |
| `delete_volume` | `disks_controller.rb:14` | Always | `disks/_volume_change.html.erb:37`, a dialog | **Always** |
| `replace_database` | `instances_controller.rb:15` | Always | `instances/_postgres_dialogs.html.erb:122`, a dialog | **Always** |
| `remove_access_protection` | `access_control_controller.rb:14` (a hostname, or a list's last address) | Always | `instances/_access_control_dialogs.html.erb:67` and `:134`, dialogs | **Always** |
| `change_integration` | `integrations_controller.rb:6` and `:8` | GitHub App always, the others by the window | `integrations/edit.html.erb:70` | **Always**, every integration |
| `replace_second_factor` | `second_factors_controller.rb:34` | Always | `second_factors/setup.html.erb:12` | **Always** |
| `replace_recovery_codes` | `second_factors_controller.rb:72` | Always | `second_factors/new_recovery_codes.html.erb:7` | **Always** |
| `skip_rebuild_backup` | `instances_controller.rb:17` | Always | `instances/_rebuild_dialog.html.erb:44`, a dialog | Question 1 |
| `resume_move` | `change_requests_controller.rb:21` | Always | `change_requests/_move_ways.html.erb:13` | Question 1 |
| `abandon_move` | `change_requests_controller.rb:23` | Always | `change_requests/_move_ways.html.erb:23` | Question 1 |
| `upgrade_postgres` | `postgres_controller.rb:8` | Always | `instances/_postgres_dialogs.html.erb:201`, a dialog | Question 1 |
| `promote_image` | `images_controller.rb:7` | Always | `images/show.html.erb:53` | Question 1 |
| `change_service_secret` | `service_secrets_controller.rb:5` | By the window | `service_secrets/index.html.erb:30` (every row) and `:53` | Question 1 |
| `change_host_capacity` | `sizes_controller.rb:5` | By the window | `sizes/show.html.erb:26` | Question 1 |

The box on `second_factors/setup.html.erb`'s scan step stays: it proves the new phone was set up and approves nothing.

**A fault this removes:** `images/show.html.erb:53` draws the box without `ask: true` though the controller always asks. Within 5 minutes of a code the page says none is needed, shows no box, and the post is refused.

### What surrounds it

- **Refusals of its own:** `second_factors_controller.rb:105` and `disks_controller.rb:101` override `second_factor_refused` to show their form again. Everything else gets the refused page, **which has no box**: it says to go back and type a code. Without the boxes that would leave no way on without JavaScript.
- **Checks before the code**, so a slip doesn't spend one: the typed name (`access_control_controller.rb:12-13`, `disks_controller.rb:13`, `instances_controller.rb:14`, `change_requests_controller.rb:22`), the power-off tick and a move's or a legacy tenant's own refusals (`change_requests_controller.rb:18-19`). A changed plan isn't among them: it is found after the code.
- **An approval's plan:** the form posts `plan_hash`; `ChangeRequest#approve!` (`models/change_request.rb:500`) compares it under the row lock and records the fingerprint and commits it approved.
- **Forms** that take typing post outside Turbo (`data-turbo="false"`), since Turbo reloads after a deploy and loses the answer; `javascript/application.js` stops their double submits.
- **Dialogs** are drawn open by the server; `drawer_controller.js` makes them modal, closes on Escape or a click outside, and gives focus back.
- **Live pages** refresh by morphing (Overview, Instances, an instance, Images). A change's page doesn't while it waits for approval (`models/change_page.rb:33`).
- **Sessions** end after 2 hours idle or 12 hours, or on sign-out, in the server's records (`console/config/initializers/session_store.rb`, `models/operator_session.rb`). Any request counts as activity. **A live page's own refreshes do too:** Overview refreshes when any run starts, and runner and tunnel reads start every 5 minutes, so an Overview left open may never go idle.
- **Audit log:** every code typed is an entry with its purpose, method and when the window ends, or why it was refused; locks, recovery codes, set up, replacement and reset have their own. An action done inside the window leaves no second-factor entry.
- **Values that can't be shown again:** a service secret, and an integration's credential, the GitHub App's key included (a text area, not a file). No gated form uploads a file.
- **A recovery code is 10 characters**, shown as two groups of five. 16 is only the box's limit.

## The build

### The server decides, in the action's own request

One post still checks the code and does the action. There is no "is a code needed?" address and no separate "check this code" one.

1. The purpose alone says whether a new code is always needed: one list beside `PURPOSES`, in place of each controller's `fresh:`. A purpose on neither list stops the app at boot.
2. The form's script posts the form as it is, **without a code**, to the form's own action, with a header saying a script is asking.
3. The checks that run before the code today still run first. The plan fingerprint joins them, so a changed plan is refused before a code is asked for. `approve!` checks it again under its lock.
4. If a code is needed, the server answers 403 (429 when locked) with the status, tries left or lock time, and **the action's words from its own records**. Nothing was done.
5. The dialog opens with those words. The code goes with the same form to the same action. Each answer is a new decision.
6. If no code is needed, step 2 already did the action.

So there is no race: a page never decides that a code isn't needed, and 8 hours ending between page and post just opens the dialog. A code is never sent before the action it is for is known. The script always asks first, even for an action that always needs a code: one path.

The header changes only the form of the answer, never the check. A forged post without it gets the refused page.

### Answers to the script

| Answer | What the script does |
|---|---|
| A refusal of the code | Shows it in the dialog |
| A redirect, sent as its address in the body, since a script can't read one | Goes there. The notice stays in the session for that page. If only the part after `#` differs, it reloads |
| A page: a refused form (422), or the new recovery codes | Draws it in place of this one, with its title and its "don't keep in Turbo's cache" mark |
| Signed out meanwhile | A redirect like any other, to sign-in |
| No answer, or one that isn't the console's | "No answer" in the dialog. Never sent again by itself: it may have gone through |

The conversion of redirects sits in `ApplicationController`, for requests with the header only.

### What stays true

- **Exact plan.** Both posts carry the fingerprint the page was drawn with, from the page, never from the dialog. If the plan changes while the dialog is open, the approval is refused with "Something changed since you opened this page". The page doesn't refresh under the dialog, as today.
- **CSRF.** The form's own token goes with both posts. A missing or wrong one is refused before anything else.
- **The lock.** Unchanged, and it still holds inside the 8 hours. The dialog then shows the time and no field.
- **Replay.** A code still works once.
- **Rows and transactions.** Moving phones and new recovery codes keep the check and what it allows under one lock (`with_factor_locked`).
- **No caching or logging.** Refusals are `no-store`; the code's parameter is already filtered from logs. The script keeps the code only until it is sent.

### Two times that must not follow the 8 hours

- **Finishing a move to a new phone** keeps its own 5 minutes. It shares today's constant, so changing that alone would leave a move open all day.
- **Codes accepted before the deploy** were accepted for 5 minutes. A migration clears `second_factor_passed_at`, so none becomes 8 hours.

### The dialog

- One `<dialog>` in the layout, outside every form and page dialog, kept across Turbo's renders. Opened with `showModal()`, it sits above an open dialog. Escape, Cancel or a click outside closes only it.
- While it is open, live refreshes wait, so nothing behind it is redrawn.
- One post at a time. The field is read-only while checking. The same rejected code isn't sent again by itself.
- **6 digits:** spaces are ignored; `inputmode="numeric"`, `autocomplete="one-time-code"`. A pasted, filled or typed sixth digit sends it, and so does Enter.
- **Recovery code:** its own field behind "Use a recovery code", with a Continue button and no automatic send; `autocomplete="off"`. After it is accepted, the next page says how many are left.
- **Password managers:** the field is a plain text field, never `type="password"`, in a form of its own, so a code isn't offered for saving and a secret behind it isn't taken for a sign-in.
- **No authenticator:** Set one up opens in a new tab. The code that turns it on counts as accepted, as today, so pressing the button again goes through.
- **Phone:** near the top, above the keyboard, with a field of at least 16 px text so the page doesn't zoom.

**Accessibility.** The title is the dialog's name, so the action is read first. Focus goes to the field, and back to the button that was pressed. "Six digits. Sent as soon as the sixth is typed" is read with the field. Errors are `role="alert"`, tied to the field with `aria-describedby` and `aria-invalid`; "Checking" is `role="status"`. The page behind is inert.

### Without JavaScript

Buttons post as plain forms. If a code is needed, the refused page answers, now with the action's words and a box (`code-dialog-states.html#no-script`). It carries what the form had as hidden fields, the plan fingerprint included. A secret is never sent back: the page has an empty field for it. The same page answers when the script failed to load.

### The words

Each action supplies its own, after "Enter your code to": "approve Grow volume data on db-1", "delete volume logs on db-1", "replace database app on db-1", "remove protection from app.example.net", "save the secret DB_PASSWORD", "change vSphere", "make new recovery codes", "move to a new phone". Lines that explain the code on pages go (`integrations/edit.html.erb:67`, `sizes/show.html.erb:28`, the "fresh code" in `_access_control_dialogs.html.erb:99`).

## What gets weaker, and what still holds

**Weaker.** Today a stolen cookie or an unlocked computer can approve nothing. From now on, for up to 8 hours after a code, whoever has that session can approve any waiting change, or open one and approve it: create, resize, move, rebuild or **retire an instance**, change access rules and services. Typed names don't stop them, since the name is on the page. Two hours idle doesn't reliably end it while a live page is open. ADR 0006 says a stolen cookie can't approve; that stops being true.

**Still holds.**

- The actions on the always list need the phone every time. With question 1's suggestions, that covers erasing a volume, replacing a database, opening a site to the internet, and changing an integration's credential. Service secrets aren't on it.
- A volume survives its instance being retired or rebuilt (ADR 0017), so retiring doesn't erase it. What is on a system disk is lost.
- A thief can't add a phone, make recovery codes or read a saved credential.
- Another device or browser needs its own code. Sign-out ends the session at once, in the server's records.
- An approval binds to the plan shown, applies only from main, and is in the audit log.
- Cloudflare Access and the Google allowlist are in front; the cookie is HTTP-only, secure and `SameSite=Lax`.

## Text the build changes

Not changed in the mockup pull request. If question 1's suggestions change, so do the lists here.

**`docs/requirements.md`, FR-S.2.** "An approval needs a fresh second factor (TOTP) on the server, as in fleet-cmdb. (DEC-06)" becomes:

> - An approval needs a second factor (TOTP, or a recovery code), checked on the server. One accepted code lasts for the working session: 8 hours, for that signed-in session only, and never past its end. (DEC-06; owner, 2026-12-22)
> - A fresh second factor, a new code given for that action, is always needed to delete a volume, replace a database, remove Cloudflare Access protection, change an integration, skip a rebuild's backup, or change the authenticator (a new phone, new recovery codes). (Owner, 2026-12-22)
> - The console asks for a code in one dialog, when an action needs it. Pages and forms have no code box. (Owner, 2026-12-22)

**The same file, approvals that say "fresh":** in FR-6's grant line, "approval with a fresh second factor" becomes "approval with a second factor (FR-S.2)"; in the Cloudflare Access line, "approved with a fresh second factor" becomes "approved with a second factor (FR-S.2)"; in the PostgreSQL minor upgrade line, "with a fresh second factor" becomes "with a second factor (FR-S.2)". The lines on replacing a database, removing protection, deleting a volume and skipping a backup stay: they are on the always list.

**`docs/decisions/0006-operator-authentication.md`.** In the Decision, "Every approval (FR-S.2) needs a TOTP code checked on the server, with recovery codes and a documented console reset for a lost authenticator." becomes:

> - Every approval (FR-S.2) needs a second factor checked on the server: a TOTP code or a recovery code, with a documented console reset for a lost authenticator. One accepted code lasts for the working session, 8 hours for that signed-in session only. The actions FR-S.2 lists always need a new code. (Amended by the owner, 2026-12-22; before, every approval needed its own code.)

In the Consequences, "An approval cannot be scripted from a stolen session cookie without the authenticator." becomes:

> - For up to 8 hours after a code, a stolen or unlocked session can approve changes without the authenticator. It can't do what FR-S.2 lists as always needing a new code, and it ends with the session. The owner accepted this on 2026-12-22 for fewer prompts.

**Other ADRs** (0001, 0003, 0016, 0025) say "a fresh second factor" of approvals or the minor upgrade. Each gets one line: "Amended by ADR 0006 (2026-12-22): an approval's second factor lasts for the working session."

Also: `console/README.md`'s section on the second factor, `docs/runbooks/console-setup.md` where it describes the box, the comments that say "5-minute" or "fresh", and Q6 in the mockups index.

## Tests

- Each purpose in the table: refused without a code and nothing done, with the header and without; passes inside or outside the 8 hours as its list says; a purpose on neither list fails.
- 8 hours ending between page and post; sign-out, idle and 12-hour ends; another session of the same operator; a replacement or reset; a lock inside the 8 hours; the 5 minutes to finish moving phones; the migration.
- A plan that changes before the first post (no code asked for), and between the first and second (refused, nothing approved).
- The action's words come from the server's records, not the request.
- A secret is in no refusal, page or log line.
- In a browser: a wrong code keeps the form, a secret included; over a dialog, Escape closes one; focus in and back; a filled-in code sends once; a double press does it once; a live refresh while the dialog is open; an address that differs only after `#`; new recovery codes shown once and not kept by Back.
- Without JavaScript: each form, a secret typed again.

## Questions for the owner

1. **Which list is each other action on?** Suggested: always a new code for rebuilding **without a backup**, since it removes the way back. The 8 hours for the rest: resuming a move, abandoning one (its name is typed), changing a service secret, upgrading PostgreSQL, promoting an image, and the host's capacity.
2. **Are the 8 hours counted from the code, or do they restart with use?** Suggested: from the last accepted code, any code. Using them doesn't extend them.
3. **Does the console show how long is left, or offer "Ask again now"?** Suggested: only on Your account, one line with the time and an "Ask again now" button. Nothing on other pages.
4. **What do sign-out, idle time and another device do?** Suggested: as today. Sign-out, 2 hours idle or 12 hours signed in end it, and each device needs its own code.
5. **Should a page left open keep you signed in?** Its own refreshes count as activity today, so the 2 hours idle may never pass. Suggested: no, only what you do counts.
6. **Deleting a volume and removing protection ask twice today: to request it, then to approve it. Both times still?** Suggested: a new code for the request only. The approval uses the 8 hours. Someone at an unlocked session could then approve a deletion you had requested, but not request one.
7. **Within the 8 hours, some buttons act on one press: Remove on a service secret, Promote, Resume, Save totals. Is that fine?** Suggested: yes, except Remove, which asks "Remove DB_PASSWORD?" first. Until now only the code box stood in the way of a slip.
8. **Should the audit log show which code an action rested on?** Suggested: yes, one entry for each action done without a new code, with its purpose and when the code was accepted. Today there is none.
