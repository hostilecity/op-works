# INSTANCE-POWER: start and stop an instance

Implementation details for the GitHub issue with this key. Requirements: FR-2.5.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

**A proposal.** The owner asked for ideas; he hasn't decided on this one. New screens get mockups first, which he approves.

## Why

A stopped instance's page says "stats-1 is off" and "Powered off: can't reboot", with nothing to press: only Reboot exists. Starting it on its own means going to ESXi. INSTANCE-REBOOT left power off and power on out of its scope. An instance that is off on purpose stays a red item on the Overview and in the bell for good, which teaches people to ignore both.

## Questions for the owner

- Should Stop need the second factor, as Reboot does, or only a confirmation?
- Should a protected instance be stoppable?
- Does an apply that finds it off leave it off? Reboot's and volume grow's rules apply.

Proposed, not decided, until he approves [the mockups](../../mockups/console/power-running.html):

- An instance stopped with Stop doesn't need him. One that stopped by itself still does.

Open too, from drawing [the mockups](../../mockups/console/power-running.html), which are for review:

- While it is stopped on purpose, do checks that fail only because it is off still need him? Drawn: no.
