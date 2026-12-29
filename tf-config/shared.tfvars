# Non-secret values every project uses (ADR 0012). Credentials never go here: the console's worker passes them from
# its integrations, and tf-config/bin/tf from the ignored tf-config/terraform.tfvars. A committed value for a
# credential-bound variable (vsphere_server, vsphere_user, vsphere_password, vsphere_allow_unverified_ssl,
# cloudflare_api_token, opnsense_url, opnsense_api_key, opnsense_api_secret) fails the console's runs.

# Who may sign in over SSH to every instance is in tf-config/generated/ssh_keys.tfvars, which the console writes and which wins
# (SSH-KEYS). The same list stays here for the console's release before that, which reads only this one: it goes once the new
# release is live. Until then both must have the same keys, or nothing is planned.
admin_ssh_public_keys = [
  "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICsm881UmEuQzfqYGMH66uBO7CpvxLk/85M0ltx2FEF6 op-works-admin",
  "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPSvj3lPQC9QkDPBE9knHoUesDChT9ALbuefU4NKqALE homelab-console-worker",
]

# The Cloudflare account Cloudflare Access's applications and policies are in (CLOUDFLARE-ACCESS-SERVICE, ADR 0025): read
# by the roots with an access_control_<vm>.tf, and by the console's worker for its Access reads. Not a secret. It
# must be the account the Cloudflare integration's test names.
cloudflare_account_id = "b07afea83c5cd1c128f11e7f93542e52"

# The fleet agent release is chosen when the agent is installed, the latest fleet-cmdb serves by default (owner,
# 2026-12-17): no file here pins it.
