# UX-UNDER-WAY: work under way, and its end

Implementation details for the GitHub issue with this key. Requirements: FR-1.4, FR-S.2, FR-S.6.

From the audit of the whole console that the owner asked for on 2026-12-27 ("Do an analysis of all features and functionality to look for consistency and intuitive/frictionless UI/UX"). He approved its 16 small fixes the same day. These are the six about work under way and its end; how each looks and works is design.

| | Before | Now |
|---|---|---|
| S1 | A change that fails its checks reads "Not done", and nothing tells him | It is in "Didn't finish", the bell, the Overview, Instances and its instance's Settings until it is made again or dismissed |
| S2 | An instance's page says nothing of a change under way | One line under the header on every tab, on its tenant's page too: what, for how long, Details |
| S3 | A finished change or run leads to Activity and the tenant | It links to its instance, on the tab where it shows. A done change has "Open web-1" |
| S7 | A wait says what, not how long | "usually about 7 min", from the console's own past runs |
| S11 | Refresh, Check, Sync, Test, Build now and Back up now each answer in their own way | The button says that it works, such as "Reading…", and is off until it ends. No notice, no dialog |
| S14 | A mail leads to the Overview, with UTC dates | It links to the page where the thing is dealt with, with dates in the reader's zone where that is known |

## What each does

- **S1.** It is over once a later change takes its place, its instance is gone, or he presses Dismiss, which asks for no code and is in the audit log. A change that can be tried again or rejected has no Dismiss, nor one that is half done or whose instance may be off: that stays until it is made again. A volume that it disconnected keeps it there even once the instance is gone, until the volume is dealt with. What failed more than a day before this was built stays "Not done", unless it is half done. A tenant whose setup stopped has an item of its own, so its change isn't counted twice in the bell.
- **S2.** The same line serves a change, a reboot, a stop or start, maintenance, and a new read of the instance. A queued one says that it waits, and for what where that is known. If nothing starts because the worker is down, it links to the Overview, which says so. Up to three changes have a line each.
- **S7.** The middle one of the last 20 runs of the same work that succeeded: for a change, those of its kind. Nothing with fewer than five, nor while it waits, to start or for another.
- **S11.** It holds for a run that somebody else or the schedule started too. An open page follows the run until it ends. On Instances, a read that only waits its turn doesn't hold Refresh: the other tenants can be read.

## Not here

- A notice or a mail when it is his turn: not chosen.
- Button words, dialog feet and the phone's fixes: the other ten.
