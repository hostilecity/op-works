# AGENT-VERSION: set the fleet agent version from the console

Issue #104. Built in #106. Requirement: FR-1.5. Decision: [ADR 0013](../../decisions/0013-console-owned-settings-file.md). Mockup: [fleet-agent.html](../../mockups/console/fleet-agent.html).

## What

- **Settings → Fleet agent** shows the version new VMs install at first boot and image builds record: as the last plan read it on main, with the change that set it when they agree, and the history of changes.
- **Proposing** a version needs a second factor. The web app first checks, with no credential, that fleet-cmdb serves the release's manifest on its agent hostname (with the integration's pin) and that the tag `agent-v<version>` first boot reads exists; then it opens an `agent_version` change that writes only `tf-config/generated/fleet_agent.tfvars`. One such change at a time.
- **Approving** merges the file and applies nothing: the version changes no VM that exists. The worker and `tf-config/bin/tf` read the file after `shared.tfvars`; image builds record its version.
- Agents already running update through fleet-cmdb's rollouts, not this.
