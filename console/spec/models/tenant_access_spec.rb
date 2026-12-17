require "rails_helper"

# What a tenant's rail counts on its Access signal (PROJECT-PAGES): the grants into its VMs, and those out of it, on
# other tenants' VMs, with its aliases, from main's access files.
RSpec.describe TenantAccess do
  let(:operator) { create(:operator) }
  let!(:fleet) { new_tenant!("fleet", posture: "protected") }
  let!(:sandbox) { Instance.create!(tenant: "fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, dns_name: "sandbox-vm.hostilecity.net") }
  let!(:web) { Instance.create!(tenant: "legacy/shadetree", name: "web", address: "module.web", in_git: true, in_state: true, dns_name: "web-vm.hostilecity.net") }

  def access(name, state)
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => name, "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  it "counts the grants into the tenant's VMs, and those out of it with its aliases" do
    access("sandbox", { "network" => "tenant", "tenant" => "fleet", "host" => "sandbox-vm.hostilecity.net", "exposures" => { "pg" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
                        "grants" => [ { "id" => "g000001", "exposure" => "pg", "from" => "network", "source" => "public" } ],
                        "egress" => [ { "id" => "e000001", "alias" => "github", "ports" => "443", "protocol" => "TCP" } ] })
    access("web", { "network" => "public", "host" => "web-vm.hostilecity.net", "exposures" => { "http" => { "ports" => [ "80" ], "protocol" => "TCP" } },
                    "grants" => [ { "id" => "g000002", "exposure" => "http", "from" => "tenant", "source" => "fleet" },
                                  { "id" => "g000003", "exposure" => "http", "from" => "instance", "source" => "sandbox", "source_host" => "sandbox-vm.hostilecity.net", "source_network" => "protected" } ],
                    "egress" => [] })
    access = described_class.new(tenant: fleet, instances: [ sandbox ])
    expect([ access.grants_in, access.grants_out ]).to eq([ 1, 3 ])

    # Migrated into the tenant's own file (ACCESS-PORTS): the VM's own file no longer counts.
    ChangeRequest.create!(root: "network", title: "x", kind: "access_migrate", state: "applied", merge_sha: "c" * 40, merged_at: 1.minute.from_now,
                          files: [ { "tenant_access" => { "tenant" => "fleet", "state" => { "tenant" => "fleet", "vms" => {}, "rules" => [], "egress" => [ { "id" => "e000001", "alias" => "github", "ports" => "443", "protocol" => "TCP" } ] } } },
                                   { "delete" => "tf-config/projects/network/access_sandbox.tf" } ], **ChangeRequest.requested_by(operator))
    access = described_class.new(tenant: fleet, instances: [ sandbox ])
    expect([ access.grants_in, access.grants_out ]).to eq([ 0, 3 ])
  end
end
