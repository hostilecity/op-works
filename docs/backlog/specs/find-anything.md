# FIND-ANYTHING: find anything from any page

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

**A proposal.** The owner asked for ideas; he hasn't decided on this one. New screens get mockups first, which he approves.

**This would reverse a decision.** On 2026-12-12 the owner removed the top bar's search box (FR-S.6, TOPBAR-BELL). The one removed then had never worked.

## Why

Instances, Disks and Tenants each search only themselves, and Activity has filters but no search. Going from an address in a firewall log to its instance takes picking the right list first. Runs and changes can be opened only by paging or by knowing the number's address.

## Questions for the owner

Proposed, not decided, until he approves [the mockups](../../mockups/console/search-closed.html):

- Results show while typing, by kind. Enter opens the first, and / or Cmd+K opens the search.
- It finds instances, tenants, disks, changes, addresses and settings, and never starts an action.

Open, from drawing [the mockups](../../mockups/console/search-closed.html), which are for review:

- Does the top bar get a search box again? He removed it on 2026-12-12.
- Does it find runs too? The reason above mentions them; the issue's list doesn't.
