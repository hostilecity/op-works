# FLEET-AGENT-VAR-CLEANUP: rewrite the instance files that still set fleet_agent, then drop modules/vm's fleet_agent variable

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Follows [FLEET-AGENT-SERVICE](fleet-agent-service.md); backlogged at the owner's decision of 2026-12-17.

## Why

Since FLEET-AGENT-SERVICE, whether a VM has the fleet agent is whether its services file lists `fleet_agent`, and the console no longer writes or reads `fleet_agent` in an instance file. `tf-config/modules/vm`'s `fleet_agent` variable was kept, unused, only so the instance files written before still validate and render byte for byte (their checksums are the console's).

## What it needs

1. **Rewrite the instance files through the console**, never by hand, so each checksum stays the console's (FR-2.4, ADR 0004). On main when this was backlogged, these set it:
   - `tf-config/projects/fleet/instance_fleet.tf` and `instance_sandbox.tf`
   - `tf-config/projects/homealert/instance_security.tf`
   - `tf-config/projects/platform/instance_console.tf` and `instance_lb.tf`
   - `tf-config/tenants/shadetree/instance_shadetree.tf` and `instance_stg-shadetree.tf`

   Check again with `git grep -n "fleet_agent *=" tf-config` first: a move or a resize may have rewritten some already. Each rewrite must plan with no change to the VM.
2. **Then drop the variable** from `tf-config/modules/vm/variables.tf`, once no file sets it. `spike.tf` (the phase-0 spike) stopped setting it in FLEET-AGENT-SERVICE.
3. Update the "As built" note in [`fleet-agent-service.md`](fleet-agent-service.md) that says the variable stays.

## Not in scope

The services files and the agents on those VMs: nothing changes there.
