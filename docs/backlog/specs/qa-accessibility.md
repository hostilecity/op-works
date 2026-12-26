# QA-ACCESSIBILITY: contrast, tap targets and keyboard use

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part. Checked with axe-core on 33 pages at 1400 and 390 px.

| Finding | Where | Measured |
|---|---|---|
| Grey text too light (`.none`, `#80868b` on white) | "Not measured yet", "No exposed ports", "Not attached", "Read 3 minutes ago": 12 page views | 3.68:1, needs 4.5:1 |
| Links told apart by color only | An instance's "Running in shop", and links inside sentences: 24 page views | 1.12:1 against the text beside them, needs 3:1 or an underline |
| Tap targets under 24 px | An instance's name on Disks (16 px high); a status link on a phone's Instances and Tenants cards (20 px) | needs 24 px |
| A button's spoken name leaves out its words | "See change" on Disks is read as "See orders's change" | must contain the visible words |
| No way past the menu | 10 presses of Tab before a page's first own control | a Skip to content link |

**Already right:** every button and field has a name, every page has one h1 and no repeated id, focus is visible, dialogs close with Escape, and nothing scrolls sideways from 320 px up.

**The check in CI:** `console/spec/system/accessibility_spec.rb` follows every link from the Overview, so a new screen that something links to is checked by itself, at 1400 and 390 px. axe-core comes with the `axe-core-api` gem, pinned with its checksum in `console/Gemfile.lock`. A screen that no link leads to is added to the spec's list.
