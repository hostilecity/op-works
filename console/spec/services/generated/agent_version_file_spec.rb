require "rails_helper"

# The fleet agent version file (FR-1.5, ADR 0013).
RSpec.describe Generated::AgentVersionFile do
  it "renders the committed file, header and checksum included, and reads its version back" do
    committed = Rails.root.join("..", described_class::PATH).read
    expect(described_class.new(version: described_class.read(committed)).content).to eq(committed)
    expect(Generated::Header.state(committed)).to eq(:intact)
    expect(described_class.read(described_class.new(version: "0.2.10").content)).to eq("0.2.10")
    expect(described_class.new(version: "1.0.0")).to have_attributes(path: "tf-config/generated/fleet_agent.tfvars", declarations: [])
  end

  it "takes only a bare release, so nothing can break out of the file" do
    [ "v0.2.0", "0.2", "0.2.0\"\nx = 1", "0.2.0-rc1", "", nil, 2 ].each do |version|
      expect { described_class.new(version:) }.to raise_error(ArgumentError, /bare release/), version.inspect
    end
  end
end
