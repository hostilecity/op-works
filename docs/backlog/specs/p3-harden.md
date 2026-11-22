# P3-HARDEN: CIS-aligned hardening role

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.4).

## Context

fleet-cmdb ADR 0010 sets the wording rule.

## Scope

- Role in `images/roles/harden/`, run by Packer's Ansible provisioner.
- Firewall opens only SSH by default; services declare their ports (FR-4.1).

## Acceptance criteria

- [ ] The role applies key-only SSH without root login, unattended security updates, a default-deny firewall, auditd and a minimal package set.
- [ ] No CIS benchmark text is copied; CIS section numbers appear only as references.
