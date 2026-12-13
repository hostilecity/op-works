# ADR 0010: One Terraform root per project; application config lives with the application

- Status: Proposed; naming and the per-root DNS zone superseded by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md) (2026-12-13): projects are now tenants, the four below are legacy tenants whose roots keep these paths, new tenants are `tf-config/tenants/<name>/`, and the DNS zone is per VM
- Decision issue: DEC-10
- Requirements: `FR-S.7`, `FR-0.4`, `FR-0.5`, `FR-1.2`, `AC-0.4`, `AC-0.5`

## Context

All infrastructure sits in one Terraform root, `tf-config/`, with one state: every VM, every VM's DNS record, and Shadetree's own cloud services (SES, email routing, a Cloudflare Worker and their DNS records). The owner set the console's scope to VMs, services and images, grouped by project, and wants application config to live with its application (2026-11-22).

## Decision

- Each project is its own Terraform root, `tf-config/projects/<project>/`, with its own state under a prefix in the existing state bucket (`projects/<project>`), its own DNS zone, and its own `backend.tf` and `providers.tf`. All roots call the shared `tf-config/modules/vm/`.
- The first projects are homealert (`security`), fleet (`fleet`, `sandbox`), shadetree (`shadetree`, `stg-shadetree`) and platform (`lb`; later the console's VM).
- Resources move between states with `terraform state mv` between pulled copies of the two states, then both are pushed, after taking backups. Nothing is destroyed and recreated. A project is done when its root plans with no changes.
- Shadetree's SES, email-routing and Worker resources and their getshadetree.com DNS records move to the Shadetree repository as their own root and state, run by hand there. The SES SMTP access key moves with `state mv` (an import would lose its secret) or is rotated during the move.
- The console runs plans and applies per project root, and generated files are written into the project's root (ADR 0004).

Rejected: Terraform workspaces in one root (one configuration for unlike projects, and the workspace is easy to get wrong by hand); one root per VM (providers and backends multiply, and shared lookups repeat).

## Consequences

- A plan or a mistake in one project cannot reach another project's resources, and applies for different projects can run in parallel.
- Shared lookups (datacenter, host, datastore, networks) repeat in each root; a small `vsphere_placement` module or data file keeps them identical.
- The Cloudflare token needs every project's zone; the AWS credentials leave this repository with the SES config.
- `README.md`'s Terraform commands change to run per project (`terraform -chdir=tf-config/projects/<project> …`).
