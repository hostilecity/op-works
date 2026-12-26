# QA-WORKER-DOWN: a stopped worker is the first thing that needs the owner

Implementation details for the GitHub issue with this key. Requirements: FR-1.4, NFR-3.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

## What happens today

With the worker stopped and nothing else wrong, the Overview's heading is "Nothing needs you" and the bell is empty. One grey line under the heading says "The console's worker isn't running, so nothing is being checked." With other things to do, that line is the only sign too.

Without the worker no change applies, no backup is checked and no alert email is sent, so it is the most urgent thing the page can say.

## To do

- One item, from the same source as the bell and the heading (OVERVIEW-V2's rule), with one line on what to do.
