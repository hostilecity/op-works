# INSTANCE-PAGE: build the instance page redesign

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.2).

## Context

The instance page stacks drift, access, backups, sizes, services, resize, retire, details and agent in one long column, and it's hard to tell at a glance whether an instance is fine. The redesign is drawn in `docs/mockups/console/instance-v2-{overview,services,access,backups,settings}.html` with `instance-page.css` (PR #194). That PR was merged without the owner's approval, so the mockups and the built page are approved together on the build's pull request (#202).

## Scope

- **Header:** the instance's state and protection beside its name; Resize, Change services and Refresh; its project, address, size, operating system and network.
- **Health rail:** configuration, backups, services, fleet agent and disk, each a one-line state with its level shown by a mark and colour, linking to the tab (and card) where it is acted on. The fleet agent signal says only that the agent was provisioned (FR-1.3).
  **Amended (owner, 2026-12-17):** the rail has no Backups or Fleet agent signal. The Services signal sums up the VM's services, PostgreSQL's backups and the fleet agent, worst first (`InstancesHelper#services_signal`): the services file (not recorded, edited by hand, none); then the worst of a drifted or failed services check, a backup check that is a problem or failed, an installed agent offline or stale in fleet-cmdb (read once FLEET-AGENT-SERVICE lands) and PostgreSQL without a backup policy, failure before warning; then no check yet, or N services in sync. The rail is Configuration, Services and Disk.
- **Tabs, in `?tab=`:** Overview (configuration, about, fleet agent), Services (services, change services, sizes), Access, Backups, Settings (resize, retire). Redirects and a refused form's answer land on their tab.

## Acceptance criteria

- [ ] The owner has approved the instance-v2 mockups (docs/mockups/console/instance-v2-*.html) and the built page's screenshots at desktop and phone widths.
- [ ] Every rail signal state, every tab and the redirects back to a tab are covered by specs.
