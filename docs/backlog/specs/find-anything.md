# FIND-ANYTHING: find anything from any page

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

The owner approved it with [its mockups](../../mockups/console/search-closed.html) on 2026-12-26.

**This reverses a decision.** On 2026-12-12 the owner removed the top bar's search box (FR-S.6, TOPBAR-BELL), which had never worked. On 2026-12-26 he chose to have one again.

## Why

Instances, Disks and Tenants each search only themselves, and Activity has filters but no search. Going from an address in a firewall log to its instance takes picking the right list first. Runs and changes can be opened only by paging or by knowing the number's address.

## Decided (owner, 2026-12-26)

- **The top bar gets a search box again,** on every page.
- **It finds instances, tenants, disks, changes, addresses and settings.** It finds pages and never starts an action. Runs aren't among them: he wasn't asked about those.
- **Results show while typing,** by kind. Enter opens the first, and / or Cmd+K opens the search.
