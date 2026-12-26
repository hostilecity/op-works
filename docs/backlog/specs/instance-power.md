# INSTANCE-POWER: start and stop an instance

Implementation details for the GitHub issue with this key. Requirements: FR-2.5.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

The owner approved it with [its mockups](../../mockups/console/power-running.html) on 2026-12-26.

## Why

A stopped instance's page says "stats-1 is off" and "Powered off: can't reboot", with nothing to press: only Reboot exists. Starting it on its own means going to ESXi. INSTANCE-REBOOT left power off and power on out of its scope. An instance that is off on purpose stays a red item on the Overview and in the bell for good, which teaches people to ignore both.

## Decided (owner, 2026-12-26)

- **Stop asks for the second factor,** as Reboot does.
- **A protected instance can be stopped.**
- **A change that finds an instance off leaves it off.** Reboot's and volume grow's rules apply.
- **One stopped from the console isn't among what needs the owner,** nor are checks that fail only because it is off. One that goes off in any other way still is.
