# UX-CONSISTENCY: the same thing looks and is said the same everywhere

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an analysis of every page, tab, dialog and state on 2026-12-27, which the owner asked for: main at fd576eea with two open pull requests, run on its own with made-up data, in Chromium at 1400 and 390 px. No real host, integration or worker took part.

The owner approved these ten small fixes on 2026-12-27. The words in them are ours. All ten are built: rows 4, 5, 6 and 8 in #649, the rest in #648.

| | Where | Before | Now |
|---|---|---|---|
| 1 | The foot of a dialog | Five wordings for "this needs your approval", and none on Resize, Rename, Rebuild, Move and Retire, which looked like Reboot, which acts at once | "Needs approval" in the foot of each that opens a change, and of no other |
| 2 | The button that ends a dialog | "Open change" in eleven forms, and as the link to a change that is there already | What it does: Install, Save, Add rule, Remove, Create tenant. The link to an open change says "Review" |
| 3 | What can't be done now | Buttons that refused once pressed, with nowhere to go: Back up now, Test restore, Check backups now, Check now, Sync now and the tabs' Refresh. Cloudflare Access said "Available", then couldn't be installed | A short reason in the button's place, linked to where it is put right |
| 4 | Instances and Images | Which instances run an older image was only on each one's own page | A count on Images, and a filter on Instances. Rebuilding them together wasn't chosen |
| 5 | A phone's "…" menu | It opened off the screen when no button was beside it | It opens on the screen |
| 6 | Fields on a phone | 13 or 14 px, so an iPhone zooms in on each | 16 px |
| 7 | What is asked first | Removing an outbound rule or a size, rejecting or cancelling a change and restarting containers again used the browser's own box | The console's own dialog (`shared/_ask`, the `ask` helper) |
| 8 | First run | The authenticator was asked for once the first form was filled in | It is the first step |
| 9 | Words | Ansible, Terraform, plans, pull requests, file names, ADR numbers and "VM" in what one reads to decide | What happens to one's things. The rest is in each page's closed Details |
| 10 | Facts | "A new build every Sunday" over "Next build: Saturday"; the host's disk as 1.1 of 3.9 TB and as 1120 of 4000 GB; four ways to say how old something is; "60m 0s"; one difference with two names; buttons outside a dialog's foot | "A new build every week"; GB, as they were typed; "Read 4 minutes ago", its age leading to the run; "1 h"; "Changed outside the console" wherever something was, "Not as it should be" where that isn't known; every dialog's buttons in its foot |

What is lost, what goes down and who can reach what stay said where one decides.

Six other fixes from the same analysis, about work under way and how it ends, are another change.

## Parts to reuse

- `needs_approval`: the foot's words. With a change to join, "Needs approval, with change #74".
- `ask(question, says, danger:, approval:)`: a form's data for the dialog that asks first. No form uses `turbo_confirm` itself (`spec/system/ask_dialog_spec.rb`).
- `needs_integrations(:vm_access, …)`: "Set up Instance access first", linked, or nil when they are set up.
- `read_line(time, run:)` and `duration_words(seconds)`: how old and how long.
