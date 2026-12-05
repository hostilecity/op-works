# Non-secret values every project uses (ADR 0012). Credentials never go here: the console's worker passes them from
# its integrations, and tf-config/bin/tf from the ignored tf-config/terraform.tfvars. A committed value for a
# credential-bound variable (vsphere_server, vsphere_user, vsphere_password, vsphere_allow_unverified_ssl,
# cloudflare_api_token) fails the console's runs.

# The hostilecity.net zone, where every project's VM records live.
cloudflare_zone_id = "ed3652d139200623d4f5f5aaad0d46bf"

# The OVF the six imported VMs were deployed from. Part of their recorded configuration: keep it as it was at
# creation, or every plan shows a change to them. New VMs use the image in console/config/console.yml instead.
local_ovf_path = "/Users/ryantulino/Downloads/build.ova"

# Who may SSH in as admin_user on VMs created from now on (cloud-init). Existing VMs keep the keys they were made with.
admin_ssh_public_keys = [
  "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICsm881UmEuQzfqYGMH66uBO7CpvxLk/85M0ltx2FEF6 rtulino@gmail.com",
]

# The fleet agent release new VMs install at first boot, and image builds record: the bare version, imported in
# fleet-cmdb. Agents already running update through fleet-cmdb's own rollouts, not this.
fleet_agent_version = "0.1.1"
