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

## As built (2026-12-26)

`Finder` (`console/app/models/finder.rb`) looks, `SearchesController` answers, and `find_controller.js` shows the list under the box. Without script, Enter opens the same list as a page, `/search`.

| Kind | Found by | Opens |
|---|---|---|
| Instances | name, DNS name, IP address, public hostname | its page |
| Tenants | name, network; the tenant whose network a whole address is in, when no instance has it | its page |
| Disks | a volume's name, an instance's name | its instance's Disks tab, or Disks |
| Changes | number (12 or #12), title, also in the words it is shown with ("Resized web-1"), instance name, also from before a rename | its page |
| Settings | an integration, Sizes and capacity, Service secrets, Your account | its page |

- **From 2 characters, up to 5 of a kind:** the exact match first, then what begins with the text, then what holds it; changes newest first.
- **Nothing removed is found,** nor any run. Every operator can open every page, so results aren't filtered by person. Of a service's settings only its public hostnames are looked at.
- **Keyboard:** / or Cmd+K or Ctrl+K opens it, not from a field (for /) or a dialog. The arrow keys move through the results, which are links with real focus. Escape closes the list, and a second one empties the box, or on a phone closes it and goes back to its button. How many were found is said to a screen reader.
- **The same number of queries** whatever there is.
