# PROJECT-PAGES: Projects pages in place of the global project chooser

> **2026-12-13, ADR 0023:** Projects becomes Tenants (TENANT-RENAME): `projects.html`, `project.html` and `project-legacy.html` are replaced by `tenants.html`, `tenant.html` and `tenant-legacy.html`; `project-access.html`, `project-activity.html`, `project-backups.html` and `project-creating.html` are renamed `tenant-*.html`; and a legacy tenant's page offers only Move VMs out. The page structure, tabs and filters stand.

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-S.7, FR-1.2. Decision: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) (a project is its tenant one to one; no platform tenant; the three existing /24s are legacy). Builds on ACCESS-SEGMENTS, whose Tenants page, Create tenant and Move to tenant it renames and links. The owner decided this on 2026-12-12.

Mockups (`docs/mockups/console/`, with `projects.css`, `instance-page.css`, `instances-table.css` and `topbar.css`):

- `projects.html`: the list.
- A project's page, one mockup per tab: `project.html` (VMs), `project-access.html`, `project-activity.html` and `project-backups.html`.
- Request VM refused: `project-creating.html` (tenant creating) and `project-legacy.html` (no tenant).
- `instances-project.html`: the Instances list with its own Project filter.

## Scope

- **No global project chooser.** The header's project select goes (`shared/_top_bar.html.erb`), and nothing carries a chosen project from page to page. Requests, moves and grants are per project, so they start from the project's page.
- **Tenants becomes Projects**, in the navigation (`ApplicationHelper::NAV`, after Instances, with the tenants icon) and on the page ACCESS-SEGMENTS builds (approved mockups `tenants.html`, `tenant-new.html`, `tenant-change.html`). The list is unchanged otherwise:
  - each project in `config/console.yml` with its tenant (posture, VLAN, /28, VMs against 13, state), or a Legacy badge and Create tenant;
  - VMs to move;
  - room left in each posture.

  Each name links to the project's page. Create tenant and the tenant's change keep ACCESS-SEGMENTS' pages. Routes: `/projects` and `/projects/:project`. A `/tenants` path, if ACCESS-SEGMENTS shipped one, redirects.
- **A project's page** (`/projects/:project`, unknown names 404):
  - **Header:**
    - the name, the tenant's state (Creating, Waiting for you, Ready, Deleting) and posture;
    - facts: VLAN and /28, gateway, the change that made it, and the Terraform root;
    - a legacy project shows Legacy, the legacy /24s its VMs are on, and Create tenant.
  - **Rail,** as on the instance page. Each signal links to its tab:
    - VMs against 13, and how many are still on a legacy /24;
    - instances needing attention (`instance_rows`);
    - changes waiting for approval;
    - grants in and out;
    - backups. *Removed (owner, 2026-12-17): a VM's backups are in its Services signal, which Needs attention counts.*
  - **Tabs** (`?tab=`, as `InstancesHelper::INSTANCE_TABS` does, with `instance-page.css`'s tab style):
    - **VMs:** the project's instances with the Instances list's row style (`instances-table.css`, `instance_rows`), with a **Network** column in place of Agent: "Tenant fleet", or "Legacy protected /24" with a link to the VM's Settings tab to move it. A callout names each VM still to move.
    - **Access:** read-only.
      - **In:** each port the project's VMs expose and who may reach it.
      - **Out:** what the project's tenant may reach: other projects' VMs whose grants name it as a source, and its outbound (egress) aliases.
      - **Inside the tenant:** a line saying its VMs reach each other freely.
      - Read from main's access files in the network project, as `AccessRequest#current` reads one VM's. Each row links to the VM's Access tab, where grants change.
    - **Activity:** the five newest `ChangeRequest`s and `Run`s with this project, each linking to its page, with "All" links to Activity filtered to the project.
    - **Backups:** *removed with its tab, partial and `TenantPage#backups` (owner, 2026-12-17): backups are on each VM's PostgreSQL tab, and `?tab=backups` shows VMs.* Was: per VM, its policy (`InstanceService#backup_policy?`), its latest `BackupCheck` status and its last restore test, each linking to the VM's Backups tab.
  - **Request VM** starts here, with the project fixed (`/projects/:project/request`, or `new_vm_request_path(project:)`).
    - While the tenant is creating, waiting or deleting, the button is shown disabled with a callout: why, and a link to the tenant's change.
    - With no tenant, the callout links to Create tenant.
    - The request form refuses the same way if reached by its address. This is ACCESS-SEGMENTS' rule (no new VM on a legacy /24), shown before the form.
- **Lists filter by project in their own filters**, with a Project select ("All projects", then each project) whose value is the `project` query parameter. Nothing carries it to other pages. The mockup shows Instances (`instances-project.html`): with a project chosen, the project beneath each name is left out, and the count names the project and links to its page.
  - Instances: in the filter row, beside the OS select.
  - Activity: in its filter card (`RunList` already takes `project`).
  - Overview: a select above its cards.
  - Services: the same. *The Services page is removed (owner, 2026-12-17): services are managed on each instance's page.*
  - Backups: none. The `/backups` placeholder (`pages/area`) and its navigation entry are removed (owner, 2026-12-17).
- **Request VM elsewhere:** Instances' and Overview's Request VM go to the chosen project's request when the list is filtered to one. Unfiltered, they open the form, whose Project select lists ready tenants only and names why each other project can't take a VM (proposed).

## What changes where `current_project` is used today

`grep -rn current_project console/app` (main, 2026-12-12). `ApplicationHelper#current_project` reads `params[:project]` for the chooser. It goes, and each list reads its own filter instead: a small `project_filter` helper with the same checks (a known project or nil), used only by the lists below, never by the layout.

| Where | Today | After |
|---|---|---|
| `helpers/application_helper.rb:67-75` (`projects`, `current_project`) | The chooser's value, for every page | `current_project` removed; a `project_filter(params)` helper with the same check, for lists only |
| `views/shared/_top_bar.html.erb:3` | Logo links to `root_path(project:)` | `root_path` |
| `views/shared/_top_bar.html.erb:7-12` | The project select and its autosubmit form | Removed |
| `views/shared/_nav.html.erb:3` | Every nav link carries `project:` | Plain paths; Projects added to `NAV` |
| `controllers/instances_controller.rb:12` | Comment: "the header's project chooser scopes it" | "the Project select in the filter row scopes it" |
| `controllers/instances_controller.rb:22` | `in_project(current_project)` | `in_project(@filters[:project])` |
| `controllers/instances_controller.rb:164` | Refresh returns to Overview or Instances with the project | Returns with the list's own `project` filter |
| `controllers/instances_controller.rb:221` | `projects` for Refresh: the chosen one or all | The filter's project, or all |
| `controllers/instances_controller.rb:227` | `refuse_unknown_project` checks the chooser's value | Checks the filter's value, same redirect |
| `helpers/instances_helper.rb:77` | `instances_list_path` merges the chosen project | `project` is one of `@filters` |
| `views/instances/index.html.erb:11, 14, 20` | Refresh, Request VM and the hidden filter fields carry the project | Carry the filter; a Project select joins the filter row |
| `views/instances/index.html.erb:42, 64, 94, 101` | Caption, project under each name, "Show all" and "Sort by attention" links | Same, from the filter |
| `controllers/vm_requests_controller.rb:8` | Defaults to the chosen project or the first | Takes the project from the project's page (or the form's select), refused unless its tenant is ready |
| `views/vm_requests/new.html.erb:22` | The form's Project select lists every project | Lists only projects whose tenant is ready; each other project named with why it can't take a VM. Fixed (no select) when reached from a project's page |
| `controllers/services_controller.rb:6`, `views/services/index.html.erb:3-4` | Scoped by the chooser, with a "Project:" chip | A Project select in the page's filter |
| `controllers/pages_controller.rb:13`, `views/pages/overview.html.erb:8, 9, 13, 14, 28, 59, 83` | Overview scoped by the chooser; its links carry it | A Project select at the top; links carry the filter |
| `views/pages/area.html.erb:2-3` | The Backups placeholder's "Project:" chip | Removed; Backups gets its select when built |
| `models/run_list.rb`, `views/runs/index.html.erb:11, 16, 21` | `project` from the chooser, kept by a hidden field and Clear; `filtered?` ignores `project` (`filter_params.except(:project)`) | A Project select in the filter card; Clear clears it too; `filtered?` counts `project`, since it's now one of the card's own filters |
| `javascript/controllers/autosubmit_controller.js` | Comment names the chooser | Comment updated; still used by Instances' filters |
| Comments naming "the picker" (`pages_controller.rb:11`, `images_controller.rb:4`, `run_list.rb:2`, `overview.html.erb:1`) | Describe the chooser | Describe the page's own filter |

`docs/requirements.md` changes with the build: FR-S.6's top bar loses "the project picker (FR-S.7)" (TOPBAR-BELL already took out search and added the bell), and FR-S.7's "every page can filter by it" becomes "every list filters by it, and each project has its own page". Specs `spec/requests/pages_spec.rb` and `spec/requests/instances_list_spec.rb` assert the chooser today.

## Edge cases

- **A project in `config/console.yml` with no root yet:** listed, with no VMs; its page says so.
- **The network and host roots** (`Projects::NETWORK`, `Projects::HOST`) aren't projects here: they have no VMs and no page. Their changes stay on Activity.
- **A tenant being deleted:** state Deleting; Request VM is refused like Creating.
- **The console and lb** (project platform, legacy): the VMs tab shows them on the legacy protected /24, the console marked to move last, from its Settings tab (ADR 0021 section 4). Mockup `project-legacy.html`.
- **A VM on a legacy /24 in a project whose tenant is creating** (security, in homealert): the VMs tab lists it with "Legacy public /24, moves once the tenant is ready". Mockup `project-creating.html`.
- **The rail with no tenant or no VMs:** the rail is left out when the project has no tenant, or has a tenant and no VMs; the header's facts and the callout say what there is. Its signals would all read none or not applicable. Mockups `project-legacy.html` and `project-creating.html`.
- **An old link with `?project=` to a page that no longer filters** (Images, Settings): ignored.

## Test notes

- Request specs:
  - the list;
  - each tab of a ready, a creating and a legacy project;
  - Request VM refused for creating and legacy, including by address;
  - each list's Project filter, and an unknown project in a filter;
  - no page outside the lists reads `project`.
- Screenshots at 1400 and 390 pixels for the owner's approval.
