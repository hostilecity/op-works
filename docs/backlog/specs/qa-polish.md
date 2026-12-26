# QA-POLISH: small fixes that make the console look finished

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

| Where | Today | Instead |
|---|---|---|
| Edit backup settings and other tall dialogs | The buttons are below the visible part: cut in half at 1400x900, out of sight at 1280x720 and on a phone | The footer stays in view and the middle scrolls |
| Settings, Sizes and Service secrets | The line under the heading says "9 integrations", also on tabs that aren't about them, and counts those not set up | Only on Integrations: "4 of 9 set up" |
| A tenant's tabs | "Instances 1" on a tenant with 5: the number is what needs attention, but reads as how many there are | A dot, or "1 to look at" |
| The same state in different words | "In progress" and "Needs you" on a change's page, "Under way" and "Approve it" in Activity; "Not done" beside a "Didn't finish 0" filter | One word for each state everywhere. **The owner has this question open** |
| A change after its approval, before anything is done | The button says "Reject" | "Cancel" |
| A failed change with nothing to retry | "Make the change again", with no way to | A button that opens the same dialog, filled in |
| A failed change's second line | Repeats the title | Who and when only |
| A change's page | Centered, 820 px wide, while other pages start at the left | One rule for narrow pages |
| "Activity  Change #6" above a change's title | Two words side by side | A separator, or only the way back |
| An image | "2026-w51" in the list, "debian13-2026-w51" on its page and in Review | The short name |
| "View log →" on an image | An arrow no other link has | "View log" |
| Dialogs | Service dialogs have a colored icon in the title, the others don't | One style |
| PostgreSQL tab with a change open | The same sentence twice, and Edit settings and Edit schedule look ready to use | Once, with the buttons off |
| Instances, off and no longer in git; suspended with a change waiting | The row doesn't say off or suspended (from #578's review) | It does |
| Request instance, the Volumes step at desktop width | "Name", "Size" and "Mounted at" bunch at the left | Each over its column |
| PostgreSQL tab | 150 queries a page, 26 of them for changes; other pages have 33 to 93 | Load the changes once |

**Wording** full of file names, Ansible, Terraform and codes such as "(NFR-1, ADR 0025)" is PLAIN-SCREENS' work (#363): the QA saw it in the integrations' hints, Create tenant, Delete tenant, Remove PostgreSQL and Edit backup settings.
