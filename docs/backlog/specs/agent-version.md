# AGENT-VERSION: set the fleet agent version from the console

Issue #104. Built in #106. Requirement: FR-1.5. Decision: [ADR 0013](../../decisions/0013-console-owned-settings-file.md). Mockup: [fleet-agent.html](../../mockups/console/fleet-agent.html).

> **Removed (owner, 2026-12-17).** "Version for new instances could just be configurable by the service and default to the latest. Upgrades are controlled by the fleet-cmdb", and "rollbacks are also managed by fleet-cmdb". Settings, Fleet agent, its `agent_version` changes and `tf-config/generated/fleet_agent.tfvars` are gone: the release is chosen when the agent is installed (FLEET-AGENT-SERVICE, "As built: the release chosen at install"; ADR 0013 and 0008 as amended). What follows is how it was built.

## What

- **Settings → Fleet agent** shows the version new VMs install at first boot and image builds record: as the last plan read it on main, with the change that set it when they agree, and the history of changes.
- **Proposing** a version needs a second factor. The web app first checks, with no credential, that fleet-cmdb serves the release's manifest on its agent hostname (with the integration's pin) and that the tag `agent-v<version>` first boot reads exists; then it opens an `agent_version` change that writes only `tf-config/generated/fleet_agent.tfvars`. One such change at a time.
- **Approving** merges the file and applies nothing: the version changes no VM that exists. The worker and `tf-config/bin/tf` read the file after `shared.tfvars`; image builds record its version.
- Agents already running update through fleet-cmdb's rollouts, not this.
