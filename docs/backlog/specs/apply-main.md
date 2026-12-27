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

## Built

- **The change** is of kind `put_back` (`PutBackRequest`), on the tenant's root, with no file, branch or pull request. One is open for a tenant at a time.
- **What it is offered for:** drift the last plan found and applying `main` puts right. Something changed outside that `main` doesn't set is shown without the button. The rest of a tenant's root (volumes, tunnels) is recorded by the hourly plan too (`tenants.drift`).
- **`main` ahead of what was applied:** a console change that is merged and not applied is named, and the button waits for it. Anything else on `main`, such as an edit by hand, is in the plan, and the change's page says that it was never applied.
- **An instance that is off** is put back too: the provider starts a VM once it has changed it, and the worker stops it again, as after any change ([INSTANCE-POWER](instance-power.md)). The approval says so. Until 2026-12-26 it was refused. This is design, following the owner's rule that a change leaves an instance that is off as it was.
- **An instance that is suspended** is refused, before the plan, at the plan and again at the apply: the provider would wake it, and nothing suspends it again. It is powered on in ESXi first: powering it off would lose its saved memory.
- **The refusals:** a volume's Grow and Delete, a rebuild, and Cloudflare Access changes say what to put back and link to the button. It doesn't apply in four places, so the words are different there: once the refused change is merged, the rest is put right by hand; the network rules (later); and the two about deleting a legacy tenant, whose root is fixed by hand.
