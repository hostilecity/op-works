# PLAIN-SCREENS: the rest of the console says outcomes, not mechanics

Implementation details for the GitHub issue with this key. Requirements: FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21) and SETTINGS-TAB's pattern.

## Context

The owner, approving the Settings tab's redesign (2026-12-21): "If you see other components in the application that should follow in the same spirit create a backlog issue and we'll get to that next." This lists every screen and shared component of `console/app/views` that needs it, as on `main` on 2026-12-21, ordered by how often an operator sees each (an estimate from where it appears, not measured).

The change page, run page and Activity (its runs list and audit log) are covered separately, in the changes and runs mockups.

Presentation only: no check, confirmation, second factor or audit entry goes. Text an operator needs to decide safely moves into the dialog. Screens whose layout changes get mockups first; a wording-only change doesn't.

## Components

| # | Where | Process-heavy today | Instead |
|---|---|---|---|
| 1 | Instance header and rail: `instances/show`, `InstancesHelper#configuration_signal`, `#services_signal` | "Size, as vSphere reports"; "In git, created at the next apply"; "No services on main" | "Size"; "Being created"; "No services" |
| 2 | Bell: `shared/_bell`, `NeedsYouHelper` | "plan ready since…", "plan refused"; "Read from the console's own records when this page loaded." | "Ready for your approval"; "Couldn't be done", with one reason; no footnote |
| 3 | Instances list: `instances/index`, `shared/_empty` | "Observed from vSphere by each root's last plan"; "Arrives in a plan (Refresh) (requirements)" | "Updated 14:02"; "No instances yet", with Request instance |
| 4 | Overview: `pages/overview` | "Each tenant root's plan finds its instances"; "Backups start in Phase 5." | "No instances yet"; show the backups' state or drop the tile |
| 5 | Instance Overview tab, Configuration and About: `instances/show` | "git, state and vSphere agree"; "To clear it: change git to match vSphere through a pull request, or apply main (Phase 2)."; the file's path under "In git" | "Matches its settings", or the differences as Expected and Actual with one way to fix them; the file path goes to the change |
| 6 | Refusals shown in place of an action: `*Request#refusal` models | "Its file is hand-written: convert it to the generated form in a pull request whose plan shows no changes, then resize here." | A short reason that links to the fix: "Managed by hand" |
| 7 | Services tab and its cards: `_services`, `_service_card` | "Services can be added once a plan has recorded the catalog from main"; "Services are Ansible roles added by a reviewed pull request (ADR 0009)."; "Ansible check 2 hours ago" | "Refresh to see what you can add"; nothing; "Checked 2 hours ago" |
| 8 | Install and settings dialogs: `_service_dialog`, `_runner_dialog` | "It is added in the same change and installed first."; button "Open change" | "Docker is added too"; buttons "Install" and "Save". Keep the outbound rules it needs |
| 9 | Remove dialogs: `_service_remove` and each role's `uninstall` text | "the change removes it from the services file, and Ansible stops checking it"; "Opens a change. On apply, Ansible stops and disables cloudflared…, then Terraform destroys the tunnel" | One line on what stops and one on what stays; button "Remove". Keep that Docker and PostgreSQL go on running |
| 10 | PostgreSQL tab, Backups: `_postgres_tab`, `_postgres_backups` | "from the backup_agent settings on main"; repository, encryption and method beside each other; five buttons | Last backup, next one and whether it can be restored, with Back up now and Restore; the rest behind Settings |
| 11 | PostgreSQL dialogs: `_postgres_dialogs` | "Opens a change of db-1's backup settings in <path>…; Ansible applies it once you approve."; "An Ansible apply outside a change"; "Worker run, recorded in Activity" | "Save"; nothing. Keep restore's overwrite list, downtime (measured, the database's own), typed name and code |
| 12 | Service About cards: `_service_about` | "postgres, version 3"; "set by the postgres role"; "checked with --check --diff" | Version, settings and last check; the role's internals go |
| 13 | Done with INSTANCE-DISKS-TAB. Disks footnote and dialogs: `disks/index`, `_volume`, `_volume_change`, and the instance's `_disk_dialog` | "Opens a pull request", button "Open pull request"; "Its first volume turns on disk UUIDs, which powers it off"; "The apply deletes <path> and everything on it." | Buttons "Grow", "Add volume", "Attach", "Delete"; "db-1 turns off and on again"; "Deletes data and everything on it. This can't be undone." |
| 14 | Tenant Access tab and rule drawers: `tenants/_access`, `access/_plan`, `_foot`, `_drawer_*` | "What changes", a diff headed by the file's name; "Opens a pull request. Nothing changes until you approve it."; "Move them into fleet's file: one change whose plan only moves and updates in place." | One sentence, "cache-1 can reach db-1 on 5432"; button "Add rule"; "Update these rules", one button |
| 15 | Tunnel tab and route dialog: `_tunnel_tab`, `_tunnel_route_dialog` | "Defined in <path>", "Routes from: The services file on main, rendered by Ansible", "0600 root, given to the service by systemd"; "Terraform deletes its DNS record" | Name, status and routes; the rest under Details; "app.example.com stops working" |
| 16 | Access Control tab, host and dialogs: `_access_control_*`, `_access_dialog` | "from the tenant root's hourly plan #1290"; "passed to Terraform as a sensitive variable at plan and apply; git names the list"; "Saving opens a change with no pull request: a plan of main as it is…" | "Checked 14:02"; "Shared by every instance"; "Save". Keep the warnings that a hostname opens to the internet |
| 17 | Fleet agent card: `instances/show`, `vm_requests/_services_step` | "the worker installs it with Ansible and enrolls it with a one-time token from fleet-cmdb"; a paragraph on the token under Request instance | "Not installed", with Install; no paragraph |
| 18 | Request instance: `vm_requests/new`, `_volumes_step` | "The instance is written into the tenant's own root"; "an attached one leaves its retired instance's volumes file in the same change. Cloud-init formats new ones"; button "Open pull request" | "Takes the tenant's next free address"; "Ready at /srv/<name>"; button "Request instance" |
| 19 | Tenant page: `tenants/show`, `_vms` | Facts "Terraform root" and "State"; "Its first change, for its port group and VLAN device, is…"; "Write its root opens one change with the root's four generated files" | Network, posture and room; "Being created", one status line; "Finish setup". Keep the by-hand OPNsense step's exact values |
| 20 | Tenants list: `tenants/index` | "a group of instances with its own Terraform root and state"; "Pools and VLAN ranges from config/console.yml"; "tf-config/projects/" | "A group of instances with its own network"; nothing. **Done, by [TENANTS-LIST-V2](tenants-list-v2.md)** |
| 21 | Image page and Images: `images/show`, `images/index` | "Disabled in config/image_families.yml"; "It needs the GitHub and vSphere integrations, and IMAGE_BUILD_HTTP on the worker"; checksums and commit open by default | "Not offered"; a link to what isn't set up; Passed or Failed, Promote, and the record under Details |
| 22 | Second factor prompt and typed-name prompt: `second_factors/_prompt`, `shared/_confirm_name` | "The button stays off until the name matches, and the server checks it again."; "this session isn't asked again for 5 minutes" | The field alone; "Or a recovery code" stays |
| 23 | Alert emails: `Alerts::CheckJob`, `alert_mailer` | "holds 61203283968 of 85899345920 bytes and grew 9126805504 bytes"; "failed the … gate", "(AC-3.2)"; "See db-1's Backups card", which is now on its PostgreSQL tab; the link is to the home page | "71% full, full by 10 February"; "This week's image failed its checks; the current one is still in use"; one link to the page that fixes it |
| 24 | Settings, an integration: `integrations/edit`, `index`, `_check`, `Integrations::Catalog` hints | "It is sealed to a key only the worker holds."; "as Terraform's vsphere_server"; "(ADR 0021)", "(NFR-1)"; "Backup targets join this list in Phase 5." | What to paste and where to get it, one line a field; "Can be replaced, never shown". Keep the permissions a key needs |
| 25 | Settings, sizes and secrets: `sizes/show`, `service_secrets/index` | "one not created yet counts what its instance file declares"; "sealed to the worker as soon as you save it, and set for Ansible only on the runs of instances whose services name it" | "Reserved by 7 instances"; "Used by db-1" |
| 26 | Create tenant: `tenant_networks/new` | "How it's made", three numbered steps; port groups, vSwitch, Kea, alias, state prefix and file names | Name, posture and what each posture allows, the network it gets; button "Create tenant" |
| 27 | Delete tenant: `tenants/_delete`, `_legacy_delete`, `deleted`, `_assign` | Four numbered steps; "Opens a pull request that deletes the whole folder…"; "add fleet to deleted_legacy_tenants in console/config/console.yml" | "Removes fleet and its network", the typed name, one status line. Keep the by-hand steps, each as one instruction |
| 28 | Account, second factor setup: `second_factors/setup` | "it can't be made to ask (ADR 0006)" | "Google may not ask for your password" |

## Already fine

- Instances table rows, filters and row menu (`instances/_table`); the Disks table itself (`disks/index`).
- Network card, Expose port and Stop exposing (`_network`, `_expose`, `_unexpose`).
- Runner tab: Registration, Runners, Last jobs and Restart (`_runner_card`, `_runner_jobs`, `_runner_restart`).
- PostgreSQL's tiles, Databases and Hygiene lists (`_postgres_tab`, `_postgres_hygiene`), whose terms are PostgreSQL's own.
- Rule rows and Edit note's field, apart from the shared plan box and footer (14).
- Navigation, top bar, sign-in, recovery codes, flash and capacity meters.
