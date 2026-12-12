# INSTANCES-TABLE: a clearer Instances list

Implementation details for the GitHub issue with this key. Requirements: FR-1.2, FR-1.3. Mockups: `docs/mockups/console/instances-v2.html` (option A) and `instances-v2-grouped.html` (option B), with `instances-table.css`. The owner asked for a more professional table (2026-12-11).

## Scope

- **Toolbar:** title, a count ("7 instances, 2 need attention"), Refresh and Request VM. Below it, a filter box (name, address, project), a segmented All / Needs attention / Stopped with counts, and an OS select (with Unknown). The header's project chooser (`current_project`) scopes the list, as today. Filters are query parameters, so a filtered list can be linked.
- **Columns:**
  - Name: links to the instance; a lock icon marks a protected instance (`Instance#protected`, with a hidden label); the project beneath when no project is chosen.
  - Status: a dot and a word from `instance_state_of` (Running green; Stopped red; Not created yet, Not in git, Suspended, Unknown amber).
  - Needs attention.
  - Size: one value (vCPU, memory, disk).
  - Address: DNS name, IP beneath, or "No IP while stopped".
  - OS and image: the family (or Unknown) and the image week, with UBI-MOCKUPS' red "Support ended" chip where it applies.
  - Agent: as the instance file declares (Provisioned, No agent, or nothing when undeclared), with P1-AGENTS' links (Open in fleet-cmdb, Install guide). Live enrollment state stays with FLEET-STATE.
  - A row menu, a disclosure button with `aria-expanded`: Resize, Change services and Retire, as the instance page allows them (Retire and shrinking hidden for a protected instance).
- **Needs attention** shows each `InstancesHelper#instance_signals` signal at level `:warn` or `:fail`, never `:ok` or `:none`, as a chip reading the rail's label and value ("Configuration: 2 differences", "Services: check failed", "Disk: 84% used"), linking to the tab that explains it. Warn chips are amber and fail chips red, each with a hidden "Warning" or "Failure" word. A row with any chip, or a status at `:warn` or `:fail`, gets a coloured left edge (red if any is a failure) and counts as needing attention.
- **Order:** option A sorts by attention, then name (said under the table). Name, Status and Size headers sort instead when chosen, with `aria-sort` on that header only. **Option B** groups by project when no project is chosen, each group a `<tbody>` headed by a `scope="rowgroup"` cell naming its tenant (or Legacy), with attention first within a group.
- **Phone (under 760px):** each row becomes a card: name and status, the chips (left out when there are none), size and address. OS, image, agent and the menu are on the instance page.
- **Services and backups** no longer have columns: their problems show as chips, and their detail is on the instance page.

## Implementation notes

- `instance_signals` reads services, backup checks and size samples per instance. Load them for the whole page in a few queries (by project and name), not per row, and keep a spec counting the queries.

## Edge cases

- **No signals yet** (a VM never checked): no chips; "Not checked yet" stays on the instance page.
- **An imported VM without a family:** OS reads "Unknown", as today.

## Test notes

- Request specs for each filter, sort and grouping, the attention order, each chip's text and link, and the query count.
- Screenshots at 1400 and 390 pixels for the owner's approval.
