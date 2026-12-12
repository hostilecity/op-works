# INSTANCES-TABLE: a clearer Instances list

Implementation details for the GitHub issue with this key. Requirements: FR-1.2. Mockups: `docs/mockups/console/instances-v2.html` (option A) and `instances-v2-grouped.html` (option B), with `instances-table.css`. The owner asked for a more professional table (2026-12-11).

## Scope

- **Toolbar:** title, a count ("8 instances, 2 need attention"), Refresh and Request VM. Below it, a filter box (name, address, project), a segmented All / Needs attention / Stopped with counts, and Project and OS selects. Filters are query parameters, so a filtered list can be linked.
- **Columns:** Name (with Protected and the project beneath, in option A), Status (a dot and a word), Needs attention, Size (one value: vCPU, memory, disk), Address (DNS name, IP beneath), OS and image, Agent (installed or not, as the instance file declares), and a row menu (Resize, Change services, Retire, as the instance page allows).
- **Needs attention** uses `InstancesHelper#instance_signals`, the instance page's rail: each signal that isn't OK becomes a chip linking to the tab that explains it, amber for a warning and red for a failure. A row with any gets a coloured left edge and sorts first in option A.
- **Option A** lists every instance, attention first, then by name. **Option B** groups by project, each group headed by its tenant (or Legacy) with counts, attention first within a group.
- **Sorting** by Name, Status and Size through the column headers (`aria-sort`).
- **Phone (under 760px):** each row becomes a card: name and status, the attention chips (none shown when there are none), size and address. OS, image, agent and the menu are on the instance page.

## Edge cases

- **No signals yet** (a VM never checked): no chips; the rail's "not checked" stays on the instance page.
- **A stopped VM:** grey dot, "Stopped", its address "no address" when vSphere reports none.
- **An imported VM without a family:** OS reads "Unknown", as today.

## Test notes

- Request specs for each filter and sort, the attention order, and each chip linking to its tab.
- Screenshots at 1400 and 390 pixels for the owner's approval.
