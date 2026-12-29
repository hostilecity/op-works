# Agent instructions

How to work on this repository. Most of it is hand-run infrastructure (`tf-config/projects/`, `ansible/`, `images/`), documented in `README.md`. The Homelab Cloud console is planned in `docs/` and built in `console/`; for console work, follow the workflow below. Keep context small: read what a task needs, not the whole backlog.

## Workflow (console)

1. **Pick an open GitHub issue** with no unmet "Blocked by". Issues are short stubs that link a spec.
2. **Read the linked spec first**, `docs/backlog/specs/<issue key>.md`. If the issue and the spec disagree, the spec wins.
3. **Read only what the spec points to:** the requirement IDs in `docs/requirements.md` and the ADRs in `docs/decisions/`.
4. **Link the issue in every pull request** (`Closes #N`, or `Refs #N` when more PRs follow) and cite requirement IDs in titles (`FR-2.2: request a VM`).
5. **If the work changes behaviour, change the files that describe it in the same pull request:** the spec, `docs/requirements.md`, or a new ADR.
6. **Mockups come first.** Screens are approved in `docs/mockups/console/` before views are built. They follow the [screen principles](docs/mockups/README.md#screen-principles-owner-2026-12-21). A pull request that adds or changes a mockup shows screenshots of each changed screen at desktop (1400 px) and phone (390 px) widths. They live on the `pr-screenshots` branch, which is never merged, so images stay out of `main`. A mockup pull request is merged only once the owner approves it, and adds, in the same pull request, the backlog issue for building its screens: an entry in `docs/backlog/issues.yml` and its spec in `docs/backlog/specs/`.

## Commands

- Backlog: `ruby docs/backlog/import.rb check`.
- Terraform: `terraform fmt -check && terraform validate` in `tf-config/`, and a `terraform plan` attached to any PR that changes it.
- Console (`console/`, once it exists): `bin/setup`, then `bin/ci`.

## Non-negotiables

- The console changes infrastructure only through pull requests and applies only merged commits on `main` (ADR 0001).
- The web app never holds provider credentials; the worker runs only catalog job types with typed parameters (ADR 0003).
- The console writes only files it generated: `instance_*` under `tf-config/projects/<project>/`, a retired instance's volumes in `volumes_<instance>.tf` in its own root (ADR 0017), a new tenant's root files and its instances' `access_control_<vm>.tf` under `tf-config/tenants/<tenant>/` (ADR 0023, ADR 0025), and the files under `tf-config/generated/` an ADR names (today `tenants.tfvars`, ADR 0021; the keys on every instance in `ssh_keys.tfvars` and those taken off all in `ssh_keys_removed.yml`, ADR 0013; `instance_*` includes an instance's deploy key, `instance_<name>.deploy.pub`, and the list of those taken off it, `instance_<name>.deploy.old`, ADR 0013); hand-written Terraform is never edited by it (ADR 0004). Its one exception deletes an emptied legacy tenant's whole root folder, hand-written files included, only with an empty state and through a pull request the owner approves (ADR 0023 point 3, LEGACY-TENANT-DELETE).
- Application config (an app's own cloud services, deploys, runtime secrets) does not belong here; it lives in the app's repository (ADR 0010).
- No secrets in the repository, issues, logs or pull-request text. Tokens reach VMs only through user data (ADR 0008).
- Hardening text is written in our own words and called "CIS-aligned", never "compliant".
- Decisions are recorded in `docs/decisions/`. Do not reverse one in code; propose a new ADR.
