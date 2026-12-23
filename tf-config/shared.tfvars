# Non-secret values every project uses (ADR 0012). Credentials never go here: the console's worker passes them from
# its integrations, and tf-config/bin/tf from the ignored tf-config/terraform.tfvars. A committed value for a
# credential-bound variable (vsphere_server, vsphere_user, vsphere_password, vsphere_allow_unverified_ssl,
# cloudflare_api_token, opnsense_url, opnsense_api_key, opnsense_api_secret) fails the console's runs.

# Who may SSH in as admin_user on VMs created from now on (cloud-init). Existing VMs keep the keys they were made with.
admin_ssh_public_keys = [
  "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICsm881UmEuQzfqYGMH66uBO7CpvxLk/85M0ltx2FEF6 op-works-admin",
  # The console's own key (Settings, Integrations, Instance access): its worker signs in with it.
  "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPSvj3lPQC9QkDPBE9knHoUesDChT9ALbuefU4NKqALE homelab-console-worker",
]

# The Cloudflare account Cloudflare Access's applications and policies are in (CLOUDFLARE-ACCESS-SERVICE, ADR 0025): read
# by the roots with an access_control_<vm>.tf, and by the console's worker for its Access reads. Not a secret. Set it to
# the account the Cloudflare integration's test names before the first install:
# cloudflare_account_id = "<32 hexadecimal characters>"

# The fleet agent release is chosen when the agent is installed, the latest fleet-cmdb serves by default (owner,
# 2026-12-17): no file here pins it.
