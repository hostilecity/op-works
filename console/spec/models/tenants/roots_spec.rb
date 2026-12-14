require "rails_helper"

# The Terraform roots the console runs (ADR 0010, ADR 0023 point 1): each tenant's, and the network and host roots.
RSpec.describe Tenants::Roots do
  it "lists the tenant roots that are written, then the system roots" do
    new_tenant!("web") # its root isn't written yet
    new_tenant!("ci", root_written: true)
    expect(described_class.vm).to eq(%w[ci legacy/fleet legacy/homealert legacy/platform legacy/shadetree])
    expect(described_class.tenants).to eq(%w[ci legacy/fleet legacy/homealert legacy/platform legacy/shadetree web])
    expect(described_class.terraform).to eq(%w[ci legacy/fleet legacy/homealert legacy/platform legacy/shadetree network host])
    Tenant.find_by!(key: "legacy/homealert").update!(deleted_at: Time.current)
    expect(described_class.tenants).not_to include("legacy/homealert")
    # A new tenant being deleted: its root's files go with the remove step, so no refresh plans it (review of #246).
    Tenant.find_by!(key: "ci").update!(state: "deleting")
    expect(described_class.vm).to eq(%w[legacy/fleet legacy/platform legacy/shadetree])
  end

  it "finds a root's folder, state prefix, lock and words from its key alone, and the key from a folder" do
    expect(%w[legacy/fleet fleet network host].map { described_class.path(_1) }).to eq(%w[tf-config/projects/fleet tf-config/tenants/fleet tf-config/projects/network tf-config/projects/host])
    expect(described_class.state_prefix("legacy/fleet")).to eq("projects/fleet")
    expect(described_class.lock_key("fleet")).to eq("terraform:tf-config/tenants/fleet")
    expect(%w[legacy/fleet fleet network].map { described_class.label(_1) }).to eq([ "fleet (Legacy)", "fleet", "network" ])
    expect(%w[tf-config/projects/fleet tf-config/tenants/fleet tf-config/projects/network tf-config/test-boot ../x].map { described_class.key_at(_1) })
      .to eq([ "legacy/fleet", "fleet", "network", nil, nil ])
    [ "../fleet", "legacy/../x", "Fleet", "legacy/", "" ].each { |key| expect { described_class.path(key) }.to raise_error(ArgumentError, /isn't a tenant's key/) }
    # The tenants file: the system roots and new tenants' roots read it, a legacy root no longer (TENANT-CREATE's hand edit)
    # unless it still declares the tenants variable (ADR 0023 point 1's exception).
    expect(%w[legacy/fleet host network fleet ../x].map { described_class.reads_tenants?(_1) }).to eq([ false, true, true, true, false ])
    legacy = Rails.root.join("../tf-config/projects")
    expect(%w[fleet homealert shadetree platform network].map { described_class.declares_tenants?(legacy.join(_1, "variables.tf")) }).to eq([ false, false, false, false, true ])
    expect(described_class.declares_tenants?(legacy.join("nowhere/variables.tf"))).to be(false)
    expect([ described_class.without_vms?("network"), described_class.without_vms?("fleet") ]).to eq([ true, false ])
  end
end
