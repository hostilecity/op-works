# APPLY-MAIN: put an instance back as it should be, from the console

Implementation details for the GitHub issue with this key. Requirements: FR-1.2, FR-S.2.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

The owner approved it with [its mockups](../../mockups/console/put-back.html) on 2026-12-26.

## Why

At least six refusals tell the owner to "apply main", and an instance's drift says "change git to match vSphere through a pull request, or apply main". The console can't apply a root's main by itself (Check and approve does it for services only, and Plan again only for a merged change that wasn't applied), so the owner is sent to a terminal exactly when something is wrong.

## To do

- A change with no pull request, as an allow list's save already is: it plans main as it is.
- Everything a plan may not do without asking today stays refused or asked about: deletes, replacements, power-off, protected instances.
- The other way, keeping the outside change by writing it to git, is left out.

## Decided (owner, 2026-12-26)

- **Put it back covers the whole tenant,** as a plan of main does. The change lists every difference before he approves.
- **A tenant that differs gets the same card and button** on its own page.
- **A merged change that was never applied doesn't get it:** it has Try again on its own page.
- **Network rules come later.**
