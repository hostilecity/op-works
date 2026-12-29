# Architecture decision records

One file per decision, numbered in the order decided. Copy `0000-template.md` to add one. An accepted ADR is not edited to reverse it; add a new ADR that supersedes it. All of these are **proposed** until the owner accepts them.

| ADR | Decision | Issue |
|---|---|---|
| [0001](0001-git-is-the-source-of-truth.md) | Git is the source of truth; changes only through pull requests (proposed; exceptions in 0023, for exposed ports by ACCESS-PORTS, approved by the owner on 2026-12-16, and for Cloudflare Access allow lists by 0025, proposed) | DEC-01 |
| [0002](0002-console-stack.md) | Console stack: Rails 8.1, PostgreSQL, Solid*, Hotwire, Tailwind (proposed) | DEC-02 |
| [0003](0003-web-and-worker-split.md) | Web and worker split; catalog-only jobs (proposed) | DEC-03 |
| [0004](0004-generated-terraform-and-vm-module.md) | A vm module and generated per-instance files (proposed; amended by 0023, and by ACCESS-PORTS for tenants' access files, approved by the owner on 2026-12-16) | DEC-04 |
| [0005](0005-weekly-image-from-iso.md) | A weekly image rebuilt from the Debian 13 ISO (proposed) | DEC-05 |
| [0006](0006-operator-authentication.md) | Operator authentication: Google allowlist, TOTP for approvals (proposed) | DEC-06 |
| [0007](0007-backups-with-restic.md) | Backups with restic and write-only VM keys (proposed) | DEC-07 |
| [0008](0008-agent-enrollment-through-fleet-cmdb.md) | Agent enrollment with a pre-registration token (opt-in; operator API later) (proposed) | DEC-08 |
| [0009](0009-service-catalog-from-ansible-roles.md) | Services are Ansible roles with closed inputs (proposed) | DEC-09 |
| [0010](0010-one-terraform-root-per-project.md) | One Terraform root and state per project; application config lives with the application (proposed) | DEC-10 |
| [0011](0011-console-deploys-with-kamal.md) | The console deploys with Kamal: web behind kamal-proxy, worker without a proxy, runs never interrupted (proposed) | DEC-11 |
| [0012](0012-terraform-values-in-git.md) | Non-secret Terraform values live in git; credentials come from the worker (proposed) | #23 |
| [0013](0013-console-owned-settings-file.md) | The console may write generated settings files: an instance's deploy key (its first, the fleet agent version, is gone) | #104 |
| [0014](0014-image-test-boot.md) | The image test boot is a throwaway VM the worker makes with Terraform, outside git (proposed) | #36 |
| [0015](0015-console-uses-fleet-cmdb-operator-api.md) | The console pre-registers and retires fleet-cmdb hosts through its operator API; the credential stays in the worker (proposed; amends 0008) | #15 |
| [0016](0016-access-policies-in-opnsense.md) | Access policies are OPNsense rules the console writes through Terraform, in a network project of its own (proposed; one file per tenant since ACCESS-PORTS, approved by the owner on 2026-12-16; console objects named `opw_` / `opw …`, as built) | ACCESS-PROVIDER |
| [0017](0017-persistent-volumes.md) | Persistent volumes are virtual disks an instance owns, kept across rebuilds (proposed) | VOLUMES-SPIKE |
| [0018](0018-database-backups.md) | Database backups per instance: pg_dump or pgBackRest, to one Google Cloud Storage bucket; supersedes 0007 (proposed) | P5-AGENT |
| [0019](0019-sentry-error-reporting.md) | The console's errors go to Sentry when `SENTRY_DSN` is set, without personal data or exception messages, capped per kind (decided by the owner 2026-12-06) | #112 |
| [0020](0020-image-families-ubuntu-2604.md) | Images come in families; Ubuntu 26.04 LTS is the second, built to fleet-cmdb's op-works baseline (proposed; amends 0005 and 0014) | UBI-SPIKE |
| [0021](0021-tenants-one-vlan-each.md) | Tenants: each project is one VLAN with one /28, filtered only by OPNsense (proposed; amends 0016; partly superseded by 0023; section 2 amended by 0024; section 3 amended by ACCESS-PORTS, approved by the owner on 2026-12-16) | ACCESS-SEGMENTS-SPIKE |
| [0022](0022-ubuntu-pro-per-vm.md) | Ubuntu Pro per VM, ESM only, attached after first boot (proposed; amends 0020) | UBI-PRO |
| [0023](0023-tenants-own-roots-cross-state-moves.md) | Tenants replace projects: each with its own root; legacy tenants emptied by cross-state moves; DNS zone per VM (proposed; owner's decisions of 2026-12-13; partly supersedes 0021 and 0010, amends 0003 and 0004, one exception to 0001) | TENANT-RENAME |
| [0024](0024-tenant-postures-explicit-egress.md) | Tenant postures: HTTP/HTTPS egress built in for public only; private takes grants only from protected tenants; only public takes the internet (accepted: owner's decisions of 2026-12-15, approved in #279; section 5, public tenants for lb and the runner: the owner, 2026-12-23, "ill do that", not built yet; amends 0021 section 2) | ACCESS-V3 |
| [0025](0025-cloudflare-access-allow-lists.md) | Cloudflare Access as generated Terraform; allow-list addresses in the console's database, passed as a sensitive variable at plan time and held in state (proposed, for the owner's approval; an exception to 0001, a generated file for 0004, worker-passed values for 0012) | CLOUDFLARE-ACCESS-SERVICE |
| [0026](0026-tenant-rails.md) | A tenant has one to three rails, each its own VLAN, /28 and posture; between them only exposed ports, Public → Protected → Private (accepted; the owner's idea and decisions of 2026-12-28; amends 0021, 0023 and 0024) | TENANT-RAILS |
