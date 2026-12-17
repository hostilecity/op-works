# Tenants' access files for specs (ACCESS-PORTS): VMs placed in a tenant or on a legacy /24, and access files main has,
# a tenant's (access_tenant_<name>.tf) or a VM's own (access_<vm>.tf).
module TenantAccessHelpers
  def placed_vm!(tenant_key, name, dns_name: "#{name}-vm.hostilecity.net")
    Instance.create!(tenant: tenant_key, name:, address: "module.#{name}", in_git: true, in_state: true, dns_name:, network: Generated::InstanceFile::TENANT, observed_at: Time.current)
  end

  def legacy_vm!(name, tenant: "legacy/platform", network: "protected")
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, dns_name: "#{name}.hostilecity.net", network:, observed_at: Time.current)
  end

  def merged_access!(files, kind: "access", at: Time.current)
    ChangeRequest.create!(root: "network", title: "x", kind:, state: "applied", merge_sha: "c" * 40, merged_at: at, files:, **ChangeRequest.requested_by(create(:operator)))
  end

  def tenant_file!(key, state, **options) = merged_access!([ { "tenant_access" => { "tenant" => key, "state" => { "vms" => {}, "rules" => [], "egress" => [] }.merge(state).merge("tenant" => key) } } ], **options)

  def vm_file!(name, state, **options) = merged_access!([ { "access" => { "name" => name, "state" => state } } ], **options)

  # A port exposed on vm, with its ports and protocol.
  def exposed!(vm, name, ports = "443", protocol = "TCP") = vm.port_exposures.create!(name:, ports: Array(ports), protocol:)
end

RSpec.configure { _1.include TenantAccessHelpers }
