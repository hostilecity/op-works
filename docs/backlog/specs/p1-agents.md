# P1-AGENTS: agent state from fleet-cmdb

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.3).

## Context

[ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)

## Scope

- Each instance shows whether it was provisioned with the fleet agent, and a link to the host in fleet-cmdb by hostname.
- No live enrollment state or liveness in the MVP; that needs the optional [FLEET-API](fleet-api.md).
- For an instance without the agent, link to fleet-cmdb's own install guide; never show install commands.

## Acceptance criteria

- [ ] Each instance shows agent opted in or not, and links to its host in fleet-cmdb; the console shows no install commands.
- [ ] The link uses the host's hostname, so it works for VMs enrolled before the console existed.

## Notes from implementation

- **Where opt-in is recorded** (owner, 2026-12-04). Each vm module call declares `fleet_agent = true` or `false` (default `false`), so git holds the record. The token is used only at creation and guestinfo is redacted after first boot, so state can't tell. The console reads the literal from the plan's `configuration` (`Runs::TerraformPlan`) into `instances.fleet_agent`. When a call leaves it out, it uses the module's default as the plan reports it. An expression it can't read, or an instance no longer in git, is shown as not declared. P2-GENERATED writes the argument from the request.
- **Existing VMs.** The agent runs on fleet, console and security only (owner, 2026-12-12; this corrects 2026-12-04's "every existing VM"), so their instance files declare `fleet_agent = true` and lb, sandbox, shadetree and stg-shadetree declare `false`. A spike VM given no token, or the console VM recreated without one, must change that literal; the token variables' descriptions say so.
- **Links.** They go to fleet-cmdb's dashboard, `fleet_cmdb_dashboard_url` in `config/console.yml` *(owner, 2026-12-17: now the fleet-cmdb integration's "Public dashboard address", a required field; ADR 0015 as amended)*. This isn't the integration's API address, which is the private agent hostname. Only a plain https origin is used. Until it's set, pages show no links and say where to set it.
  - **A host:** `<dashboard>/?q=<hostname>`. This is fleet-cmdb's fleet list filtered by name or hostname, and the hostname is the instance's name, which cloud-init sets. VMs enrolled before the console existed are found the same way, since they were named after their hosts. The search matches part of a name or hostname, so the link reads "Find <name> in fleet-cmdb".
  - **No agent:** `<dashboard>/agents/install`, fleet-cmdb's own guide. The console shows no install commands.
