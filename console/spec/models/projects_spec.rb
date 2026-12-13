require "rails_helper"

# The Terraform roots the console runs (ADR 0010, ADR 0016).
RSpec.describe Projects do
  it "is the VM projects and network, which is never a VM project (R129-4)" do
    expect(described_class.terraform).to eq([ *Rails.configuration.x.console.fetch(:projects), "network", "host" ])
    expect(described_class.network?("network")).to be(true)
    expect { described_class.check! }.not_to raise_error
    allow(Rails.configuration.x.console).to receive(:fetch).and_call_original
    allow(Rails.configuration.x.console).to receive(:fetch).with(:projects).and_return(%w[fleet network])
    expect(described_class.terraform).to eq(%w[fleet network host])
    expect { described_class.check! }.to raise_error(ArgumentError, /network is the network project/)
    allow(Rails.configuration.x.console).to receive(:fetch).with(:projects).and_return(%w[fleet host])
    expect { described_class.check! }.to raise_error(ArgumentError, /host is the host root/)
    expect(described_class.reads_tenants?("host")).to be(true)
    expect(described_class.reads_tenants?("network")).to be(true)
    expect(described_class.reads_tenants?("fleet")).to be(false) # a legacy root declares no tenants (VM-DNS-ZONE, ADR 0023)
    expect(described_class.reads_tenants?("test-boot")).to be(false)
    expect(described_class.without_vms?("host")).to be(true)
    expect(described_class.without_vms?("network")).to be(true)
    expect(described_class.without_vms?("fleet")).to be(false)
  end
end
