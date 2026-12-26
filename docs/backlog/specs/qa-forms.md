# QA-FORMS: every form shows its errors the same way

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

| Where | Today |
|---|---|
| Create tenant, a wrong name | The message is black, under the hint that says the same rule, and focus is left on the page |
| Create tenant, "What this creates" | Repeats the wrong name in every line, such as `t_Shop!` |
| Request instance, hostname | The message stays after the name is right, until Continue |
| Request instance, hostname left empty | Shows the whole rule instead of asking for a name |
| Request instance, tenant | No red border, unlike the hostname |
| Request instance, past 80% | The step gets the red error mark for what is only a question |
| Sizes | The browser's own bubble, in the browser's words |
| Selects | Some have the browser's arrow, some the console's |

Checks on the server stay as they are.
