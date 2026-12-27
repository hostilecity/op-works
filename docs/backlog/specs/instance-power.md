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
- **One that is off when it is rebuilt is turned off again** once its services are installed.

## As built (2026-12-26)

One job type, `power`, built on Reboot's: `PowerRequest` and `Power` in `console/app/models`, `Runs::PowerJob` on the worker, and what both jobs do in `Runs::GuestWork`. ADR 0001 has the exception and ADR 0003 the job.

**Stop** is in the page's menu and each row's, with a dialog that says what goes down with it: its services, "GitHub jobs wait for its runner until then." for a runner, and the hostnames of a tunnel. **Start** takes Reboot's place while it is off, without a dialog. Both ask for a code once in 8 hours.

**What blocks it** is what blocks a reboot: a change, a backup, or another run on the instance, and the console's own instance ("Runs this console: stop it in ESXi"). Another tenant's work doesn't. An apply on the same tenant waits for it. A press that hasn't started after 15 minutes does nothing.

**Its power is never cut.** A guest that hasn't shut down after 10 minutes stays on, and its page says so. If it goes off later, it counts as stopped from the console, unless a plan saw it running in between: then it is one that went off some other way.

**Stopped from the console** is `instances.stopped_at`, saved when the guest is asked. A start clears it. So does the first plan that sees the instance running, which the hourly plan does for one started in ESXi. One started and stopped again in ESXi between two plans stays marked.

**While it is off** its services, backups and sizes aren't checked, and its last readings are grey with "Last read 2 hours ago, before it stopped". What a services or backup check, or a restore test, found before the stop needs nobody until it is started: only its own page still shows it. A disk warning from before stays. Backups that were due while it was off don't alert.

**A change that finds it off:** by the vSphere provider's source, a plan doesn't compare the power and every update ends with turning the instance on. After such an apply, whatever came of it, the worker stops it again, in a run of its own, once the change's other runs are done. The approval says "web-1 is off. It is turned on for this, then off again."

- **It waits** for what is running on the instance, parked and on no worker thread: a backup or the console's own work for up to 2 hours, the guest, SSH and vSphere for up to 10 minutes. The backup timers are persistent and start up to 5 minutes late, so on an instance with backups it waits until it has been on for 6 minutes. Applies on the same tenant wait for it meanwhile.
- **It isn't lost.** `instances.stop_owed_for` has the change from before the apply until the run has started, or someone presses Stop or Start. A minute's job (`Runs.start_owed_stops!`) starts what is still owed, also after a worker was killed during the apply.
- **A failure is in "Needs you"** with its reason, until the instance is off or it is asked for again. The instance's page has Retry.
- **A rebuild:** the new instance is stopped once its volumes and services runs have succeeded. After a failed install it stays on, its page says so, and it is stopped once a Retry or a later services change has put them in. One that was stopped from the console stays marked so.

**Not tested:** a real ESXi host, guest or apply.
