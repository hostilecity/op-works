# ADR 0012: Non-secret Terraform values live in git; credentials come from the worker

- Status: Proposed
- Decision issue: #23 (P1-IMPORT)
- Requirements: `FR-S.1`, `FR-S.5`, `FR-1.2`, `NFR-1`

## Context

Every project's variables come from `tf-config/terraform.tfvars`, which git ignores and only the owner's laptop holds. It mixes two kinds of value:

- **Credentials:** vSphere and Cloudflare.
- **Plain settings:** zone IDs, the OVF and OVA paths each VM was created from, SSH public keys, the fleet agent's version and address.

The console's plan job (P1-IMPORT) runs Terraform on the worker, which has the credentials (FR-S.5) but not that file. ADR 0001 says merged commits are what the console applies, so the values a plan depends on should be reviewable in git too.

## Decision

- **Shared values:** non-secret values every project uses live in `tf-config/shared.tfvars`, committed.
- **Per-project values:** values for one project, such as its `cloudflare_zone_id`, live in that project's `terraform.auto.tfvars`, committed. Terraform reads that file on its own.
- **Credentials:** these are never committed.
  - The worker passes them as environment variables (`TF_VAR_vsphere_*`, `TF_VAR_cloudflare_api_token`, and `GOOGLE_CREDENTIALS` for the state bucket) from the integrations it alone can open.
  - By hand, `tf-config/bin/tf` passes `shared.tfvars` and then the ignored `terraform.tfvars`, which keeps only the credentials.
- **Repository credential:** the worker clones `main` with the GitHub integration's token, sent as an HTTP header in the environment, never on a command line.
- **Where credentials go is never git's to say.**
  - The worker gives `vsphere_server`, `vsphere_user` and `vsphere_allow_unverified_ssl=false` as `-var` flags after every var file, so they win.
  - A committed value for any credential-bound variable (`vsphere_server`, `vsphere_user`, `vsphere_password`, `vsphere_allow_unverified_ssl`, `cloudflare_api_token`) fails the run.
  - The ESXi host's certificate is always verified on the worker: against the integration's pin, given to Terraform as its only trust root (`SSL_CERT_FILE`), or else against the system's CAs. Hand runs keep `allow_unverified_ssl` true by default.
- **Precedence.** Later wins: the environment (`TF_VAR_*`), then `shared.tfvars`, then the project's `terraform.auto.tfvars` (passed again after `shared.tfvars`, so it beats it), then the worker's `-var` flags. `bin/tf` does the same, with the ignored `terraform.tfvars` last.

Rejected:
- Plain settings stored in the console's database: unreviewed, and lost when the console is.
- Credentials in git, even encrypted: the web container could read the repository, and ADR 0003 keeps them from it.

## Consequences

- A plan from the console and a plan from the laptop read the same values.
- Changing an OVA path or a zone is a pull request.
- The owner moves the plain settings out of `terraform.tfvars` into the committed files once. Until then, the console's plans fail with Terraform's "No value for required variable".
- An OVF or OVA path is part of the VM's recorded configuration and is ForceNew: changing it replaces the VM, so it stays as it was at creation. The vSphere provider also checks that the file exists where Terraform runs, on every plan. The VMs created from laptop paths were re-imported without a source (modules/vm/imported, #102; since VM-ONE-SHAPE, `modules/vm` without `ovf_path`, as every imported or moved VM); a VM the console creates keeps its OVA path on the worker's volume, so that file must stay while the VM exists. Since VM-ONE-SHAPE the provider's check is known to follow the configuration, not state (its spike's step 6), so dropping the path would free the file; created VMs keep it until a no-change plan without it is recorded.
- Each project's `.terraform.lock.hcl` is committed (2026-12-05: cloudflare 4.52.8, vsphere 2.12.0), so the worker and the laptop use the same provider versions. The vSphere provider has no version constraint, so the lock file is what pins it.
- The plain values moved into `shared.tfvars` on 2026-12-05. The laptop's ignored `terraform.tfvars` may keep them too, since it is read last, but should keep only credentials.
