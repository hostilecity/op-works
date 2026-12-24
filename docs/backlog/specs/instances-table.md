# INSTANCES-TABLE: a clearer Instances list

**The list is NEW-LOOK's since 2026-12-24 (owner):** a row with one status and no Agent column. [`new-look.md`](new-look.md) has it. The table below is still a tenant's page's.

Implementation details for the GitHub issue with this key. Requirements: FR-1.2, FR-1.3. Mockup: `docs/mockups/console/instances-v2.html`, with `instances-table.css`. The owner asked for a more professional table (2026-12-11) and chose option A, attention first, over grouping by project (2026-12-12).

## Scope

- **Toolbar:** title, a count ("7 instances, 2 need attention"), Refresh and Request VM. Below it, a filter box (name, address, project), a segmented All / Needs attention / Stopped with counts, and an OS select (with Unknown). The header's project chooser (`current_project`) scopes the list, as today. Filters are query parameters, so a filtered list can be linked.
- **Columns:**
  - Name: links to the instance; a lock icon marks a protected instance (`Instance#protected`, with a hidden label); the project beneath when no project is chosen.
  - Status: a dot and a word from `instance_state_of` (Running green; Stopped red; Not created yet, Not in git, Suspended, Unknown amber).
  - Needs attention.
  - Size: two lines (owner, 2026-12-12): vCPU and memory ("2 vCPU, 4 GB memory"), then the disk beneath, muted ("60 GB disk, 84% used"), with a hidden comma between them for screen readers. The use is the Disk signal's, shown only when that signal read the root filesystem (`/`) and the reading is current (within `SizeSample::STALE_AFTER`). Otherwise the line reads "60 GB disk" alone: another filesystem's use isn't the VM disk's (its chip names it, "Disk: 85% used of /srv"), and a stale reading isn't shown as current. "—" when the size isn't known; only the first line when the disk size isn't.
  - Address: DNS name, IP beneath, or "No IP while stopped".
  - OS and image: the family (or Unknown) and the image week, with UBI-MOCKUPS' red "Support ended" chip where it applies.
  - Agent: as the instance file declares (Provisioned, No agent, or nothing when undeclared), with P1-AGENTS' links (Open in fleet-cmdb, Install guide). Live enrollment state stays with FLEET-STATE.
  - A row menu, a disclosure button with `aria-expanded`: Resize, Change services and Retire, as the instance page allows them (Retire and shrinking hidden for a protected instance).
- **Needs attention** shows each `InstancesHelper#instance_signals` signal at level `:warn` or `:fail`, never `:ok` or `:none`, as a chip reading the rail's label and value ("Configuration: 2 differences", "Services: check failed", "Disk: 84% used"), linking to the tab that explains it. Warn chips are amber and fail chips red, each with a hidden "Warning" or "Failure" word. A row with any chip, or a status at `:warn` or `:fail`, gets a coloured left edge (red if any is a failure) and counts as needing attention.
- **Order:** option A sorts by attention, then name (said under the table). Name, Status and Size headers sort instead when chosen, with `aria-sort` on that header only.
- **Phone (under 760px):** each row becomes a card: name and status, the chips (left out when there are none), size and address. OS, image, agent and the menu are on the instance page.
- **Services and backups** no longer have columns: their problems show as chips, and their detail is on the instance page.

## Implementation notes

- `instance_signals` reads services, backup checks and size samples per instance. Load them for the whole page in a few queries (by project and name), not per row, and keep a spec counting the queries.

## As built

- The count beside the title is the whole list in the chosen project; each segment's count is within the filter box and the OS select.
- Status sorts by its word, Size by vCPU, then memory, then disk (unknown sizes first). Choosing a sorted header again reverses it.
- The row menu's Resize reads "Resize (grow only)" for a protected instance, and Retire is left out for a protected instance and for one no longer in git (nothing left to remove). The menu opens beside its button, so the table's scrolling never clips it.
- The page's signals come from four queries (services, backup checks, service checks, size samples), the same for one instance or many; the instance page reads its own the same way.

## Edge cases

- **No signals yet** (a VM never checked): no chips; "Not checked yet" stays on the instance page.
- **An imported VM without a family:** OS reads "Unknown", as today.

## Test notes

- Request specs for each filter, sort and grouping, the attention order, each chip's text and link, and the query count.
- Screenshots at 1400 and 390 pixels for the owner's approval.
