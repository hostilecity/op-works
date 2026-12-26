# FIRST-RUN: a new console says what to set up, in order

Implementation details for the GitHub issue with this key. Requirements: FR-1.4.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

**A proposal.** The owner asked for ideas; he hasn't decided on this one. New screens get mockups first, which he approves.

## Why

The console is meant for other people's homelabs too. A new one shows "Nothing needs you", three tall empty columns, and Request instance as the main button, which leads to a form with three errors: no domain, no instance access and no image. The order that works (vSphere, GitHub, state bucket, Cloudflare, instance access, host totals, first image, first tenant, first instance) is written nowhere in that order: `docs/runbooks/console-setup.md` covers later features, and `console/README.md` only lists the integrations.
