# P0-ENROLL-SPIKE: agent enrolls on first boot from a pre-registration token

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-0.2, AC-0.2).

## Context

fleet-cmdb's unattended path is pre-registration with a one-time token ([ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md)). In this spike the token is issued from fleet-cmdb's dashboard by hand; the API comes from [FLEET-API](fleet-api.md).

## Scope

- User data runs fleet-cmdb's documented cloud-init steps: download, verify with the release public key pinned in the image, `fleet-agent install --token-stdin`.
- Pass the token as a sensitive Terraform variable; check `terraform plan` and state output do not print it.
- Remove the two spike VMs and their fleet-cmdb hosts afterwards.

## Acceptance criteria

- [ ] Two VMs from the same template report different machine IDs and both reach Online in fleet-cmdb (AC-0.2).
- [ ] The token appears in no log on the VM or in Terraform output, and the install verifies the release signature first.
