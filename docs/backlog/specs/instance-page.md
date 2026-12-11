# INSTANCE-PAGE: build the instance page redesign

**Covers:** FR-1.2. **Mockups:** `docs/mockups/console/instance-v2-{overview,services,access,backups,settings}.html` (PR #194), approved by the owner before this work merges.

The instance page today stacks drift, access, backups, sizes, services, resize, retire, details and agent in one long column, and it's hard to tell at a glance whether an instance is fine. Build the redesign: a header with the instance's state, protection, facts and actions; a health rail of five signals (configuration, backups, services, fleet agent, disk), each a link to the tab where it is acted on; and tabs by task (Overview, Services, Access, Backups, Settings). The layout is described in `p1-drift.md`.

## Done when

- The owner has approved the mockups and the built page's screenshots at desktop and phone widths.
- Every signal state, every tab and the redirects back to a tab are covered by specs.
