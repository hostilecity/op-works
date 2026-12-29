# ADR 0013: The console may write one generated settings file: the fleet agent version

- Status: Proposed; amended by FLEET-AGENT-SERVICE (2026-12-17, for the owner's approval): the version is the one the fleet_agent role installs; superseded by the owner (2026-12-17, below): no version file, the release is chosen at install; amended by SSH-KEYS (2026-12-28, below): a tenant's deploy key; amended by DEPLOY-KEY-INSTANCE (2026-12-28, below): a deploy key belongs to one instance
- Decision issue: #104 (FR-1.5)
- Requirements: `FR-1.5`, `FR-S.1`
- Amends: ADR 0004 and the AGENTS.md rule "The console writes only files it generated, named `instance_*`"

## Context

The fleet agent release that new VMs install at first boot, and that image builds record, is `fleet_agent_version` in `tf-config/shared.tfvars` (ADR 0012), a hand-maintained file. The owner wants to change it from the console (2026-12-05). The console writes only its generated `instance_*` files, so it can't edit `shared.tfvars` without breaking the rule that it never edits hand-written Terraform.

## Decision

- **One generated settings file.** `tf-config/generated/fleet_agent.tfvars` holds only `fleet_agent_version`. The console writes it, with the generated-file header and checksum, and refuses to overwrite it if edited by hand, as with instance files.
- **Precedence.** The worker and `tf-config/bin/tf` pass it after `shared.tfvars` and before each project's `terraform.auto.tfvars`. `fleet_agent_version` leaves `shared.tfvars` once the file exists. Image builds read the version from it.
- **Only through a change.** Changing the version opens a pull request like any change (ADR 0001): planned, approved with a second factor, merged by the console. The plan, of one project, is for review: the file creates or changes no resource, so the apply merges and applies nothing, and carries nothing else on main along. One pending fleet agent change at a time. Before it opens, the web app checks that fleet-cmdb serves the release and that the tag `agent-v<version>` that first boot reads exists.
- **The rule, amended.** The console writes only generated files: `instance_*` files under `tf-config/projects/<project>/`, and the files under `tf-config/generated/` that an ADR names. Today that is `fleet_agent.tfvars` alone.

Rejected:
- The console edits the `fleet_agent_version` line in `shared.tfvars`: a smaller exception, but the console would edit a hand-maintained file, which is what the rule prevents.
- The version kept in the console's database: unreviewed, and a plan on the laptop would read a different value (ADR 0012).

## Consequences

- Existing VMs see no change when the version changes: guestinfo is ignored after creation. Agents already running update through fleet-cmdb's rollouts, not this.
- A plan on the laptop reads the same version as the worker's, from git. Each plan run records the version it found on main, which Settings shows.
- The web app makes two outbound HTTPS requests per proposal, with no credential: fleet-cmdb's release manifest on its agent hostname (with the integration's pin) and the tag on raw.githubusercontent.com. Short timeouts, side by side, keep a slow host from holding a web thread long (ADR 0003 still holds: no provider credential reaches the web app).

## Amendment: who reads the version (FLEET-AGENT-SERVICE, 2026-12-17; for the owner's approval)

VMs no longer install the agent at first boot: the `fleet_agent` role installs `fleet_agent_version` from this file when the worker's Ansible run applies the agent (ADR 0008 as amended), reading it from the same checkout as the role. Image builds still record it, and the image test boot still verifies that release (installing nothing). Changing it changes no running agent: fleet-cmdb's rollouts update those, and the role leaves an enrolled agent as it is.

## Amendment: no version file (owner, 2026-12-17)

The owner decided: "Version for new instances could just be configurable by the service and default to the latest. Upgrades are controlled by the fleet-cmdb", and "rollbacks are also managed by fleet-cmdb". So the decision above is withdrawn:

- `tf-config/generated/fleet_agent.tfvars` is deleted, and nothing passes it: not the worker, not `tf-config/bin/tf`. Settings, Fleet agent and the plan runs' reading of the file go with it. Its `agent_version` changes stay, read-only, for their history: no new one is made, and their pages show the version they set (`runs.agent_version` stays too, no longer written). The roots' `fleet_agent_version` variable stays declared, unused and null, so no root changes.
- The release is chosen when the agent is installed, the latest fleet-cmdb serves by default, and recorded as the fleet agent service's `version` input (ADR 0008 as amended). The image build reads the latest fleet-cmdb serves when it starts, and its test boot verifies that release; the build records it as before. When the releases can't be read, the build skips the agent check, says so in its log, and records no version.
- **The rule.** The console writes only generated files: `instance_*` files and the other files the ADRs name. Under `tf-config/generated/` that is now `tenants.tfvars` alone (ADR 0021).

## Amendment: a tenant's deploy key (SSH-KEYS, #693; approved by the owner with #690, 2026-12-28)

- **One file per new tenant that has a deploy key,** `tf-config/generated/ssh_keys/<tenant>.tfvars`: the key's public half, with the generated-file header and checksum. A public key is no secret. Its private half is made in the owner's browser and is never sent to the console.
- **Written by the change that makes or rebuilds an instance** in the tenant, while main hasn't got the key, so the approval of that instance covers it. Deleted with the tenant.
- **No root declares the variable,** `deploy_ssh_public_keys`, and Terraform isn't given the file. The worker and `tf-config/bin/tf` read it and add the key to `admin_ssh_public_keys` for that tenant's root. An instance file that exists stays as it is, byte for byte, and so does every root.
- **The keys on every instance** are in `tf-config/generated/ssh_keys.tfvars`, `admin_ssh_public_keys`, with the console's own. The line left `shared.tfvars` once the release that reads the new file was live. Going back to a release before that would make instances without these keys. Should `shared.tfvars` have the line again, both must agree, or nothing is planned, and no key can be added. The worker and `tf-config/bin/tf` pass it after `shared.tfvars`, for every root. Settings, SSH keys adds one by a pull request that he approves, planned in every root that has instances.
- **The list is never missing, empty or edited by hand:** the worker and `bin/tf` refuse to plan then.
- **A key on that list that nobody added in this console** stops the run that puts keys on instances, and every plan that would make one, until he keeps it with a code. One that was the console's own before is known: it is given to no instance, and the page says to take it off main. A person's key that main listed when the console first took the list is never that, even if the console signed in with it once. A new console takes the list as it finds it, once; the audit log says when.
- **The keys that were removed from every instance** are in `tf-config/generated/ssh_keys_removed.yml`: each fingerprint, with its name and when. An instance that is back late loses them by it, also when the console's database is older than the removal. The list of keys comes first: one that is added again leaves this one. A removal is merged with the code that was given for it (ADR 0001's exception), and one of the owner's own keys always stays. Rotating one of his keys changes both files in one pull request that he approves.
- **The rule.** Under `tf-config/generated/` the console writes `tenants.tfvars` (ADR 0021), the files in `ssh_keys/`, `ssh_keys.tfvars` and `ssh_keys_removed.yml`.

## Amendment: an instance's deploy key (DEPLOY-KEY-INSTANCE; approved by the owner with #710, 2026-12-28)

The owner decided on 2026-12-28 that a deploy key belongs to one instance. It takes the place of what is said above of a tenant's deploy key.

- **One file per instance that has a deploy key,** `instance_<name>.deploy.pub`, beside the instance's file: the key's public half, one line. It is one of the instance's generated files, so it is renamed, moved and retired with them.
- **A new or rebuilt instance's file reads it, only if it is there.** The file has no checksum: the console knows an edit by the key's recorded fingerprint. An instance file that exists stays as it is until its next rebuild.
- **The keys that were taken off it are in `instance_<name>.deploy.old`,** a fingerprint and a date on each line, with the generated-file header and checksum. The change that replaces or removes a key writes it. A removal is merged with the code that was given for it (ADR 0001's exception; approved by the owner on 2026-12-28). It is renamed, moved and retired with the instance.
- **The file goes into first boot's data as it is,** so no plan makes or rebuilds an instance unless its file is one plain public key: one line, no options, no link. The worker and `tf-config/bin/tf` both check it, and the worker also checks that it is the key that was approved.
- **The console makes no file in `tf-config/generated/ssh_keys/` for a new change.** A change that was proposed with a tenant's key before this went live still applies as it was approved: the worker reads that file for it, and the instance then has the key as its own. `tf-config/bin/tf` no longer reads it.
