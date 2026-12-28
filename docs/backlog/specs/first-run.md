# FIRST-RUN: a new console says what to set up, in order

Implementation details for the GitHub issue with this key. Requirements: FR-1.4.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

The owner approved it with [its mockups](../../mockups/console/first-run.html) on 2026-12-26.

## Why

The console is meant for other people's homelabs too. A new one shows "Nothing needs you", three tall empty columns, and Request instance as the main button, which leads to a form with three errors: no domain, no instance access and no image. The order that works (vSphere, GitHub, state bucket, Cloudflare, instance access, host totals, first image, first tenant, first instance) is written nowhere in that order: `docs/runbooks/console-setup.md` covers later features, and `console/README.md` only lists the integrations.

## Decided (owner, 2026-12-26)

- **The steps take the Overview's place until the first instance runs.**
- **Every step that is left can be opened,** where it is done. Only the next one has a button.
- **There are 11 steps:** ESXi host, GitHub, state bucket, Cloudflare, instance access, host totals, first image, OPNsense, ESXi host networking, first tenant, first instance. OPNsense and ESXi host networking are there because a tenant's network needs both.

**Added on 2026-12-27** (approved with [UX-CONSISTENCY](ux-consistency.md)): your authenticator app is a twelfth step, and the first, since saving any connection asks for its code. It is each person's own, and no other page waits for it. After its recovery codes one is back at the steps.

## As built (2026-12-26)

`FirstRun` (`console/app/models/first_run.rb`) has the steps and what each page needs, read from what the console has recorded.

**When it is over:** once any instance was seen to exist. `instances.first_in_state_at` is set then and never cleared, and the migration sets it for every instance recorded before. So instances that are all off or retired, or that a plan failed to read, never bring the steps back.

**When a step is done:** a connection, once its last test passed; host totals, once saved; the first image, once one is promoted; the first tenant, once it is ready with its root written; the first instance, once it exists.

**A step under way says so** in place of its purpose, and opens what it waits for: "Testing", "Its test failed", "Building now", "Built: ready to promote", "Needs you", "Starting". A worker that isn't running is said above the steps.

**Other pages, until then:** a button that couldn't work yet is replaced by what to do first, with a link to it. The server refuses Create tenant and Build now too. Refresh and a request aren't refused there: a Refresh sent anyway starts plans that fail, and the request's form says what is wrong.

| Page | Needs |
|---|---|
| Instances: Refresh | ESXi host, GitHub, state bucket, Cloudflare |
| Images: Build now | ESXi host, GitHub, Cloudflare |
| Tenants: Create tenant | what Refresh needs, OPNsense, ESXi host networking |
| Request instance | every other step |

**Not covered:** the weekly image build still starts on Sunday on a new console, and fails while its connections are missing, as before.
