require "rails_helper"

# The image families (ADR 0020, UBI-FAMILIES): config/image_families.yml, checked at boot.
RSpec.describe ImageFamilies do
  after { described_class.reset! }

  def with_families(families)
    allow(Rails.configuration.x).to receive(:image_families).and_return({ families: })
    described_class.reset!
  end

  let(:valid) do
    { debian13: { label: "Debian 13", os: "debian", release: "13", guest_id: "debian11_64Guest", template: "debian13.pkr.hcl", support_ends: Date.new(2028, 8, 31),
                  enabled: true, fleet_agent_since: "0.1.0", free_needed_gb: 8, baseline_gate: false } }
  end

  it "reads the committed file: Debian 13 and Ubuntu 26.04, both on" do
    expect(described_class.keys).to eq(%w[debian13 ubuntu2604])
    expect(described_class.enabled_keys).to eq(%w[debian13 ubuntu2604])
    expect(described_class.buildable_keys).to eq(%w[debian13 ubuntu2604])
    debian = described_class.fetch("debian13")
    expect(debian).to have_attributes(label: "Debian 13", os: "debian", guest_id: "debian11_64Guest", template: "debian13.pkr.hcl", support_ends: Date.new(2028, 8, 31))
    expect(debian.to_s).to eq("Debian 13")
    ubuntu = described_class[:ubuntu2604]
    expect(ubuntu).to have_attributes(enabled?: true, fleet_agent_since: "0.2.0", guest_id: "ubuntu64Guest")
    expect(described_class["nope"]).to be_nil
    expect { described_class.fetch("nope") }.to raise_error(ArgumentError, /unknown image family "nope"/)
    expect(described_class.by_guest_id).to eq("debian11_64Guest" => "debian13", "ubuntu64Guest" => "ubuntu2604")
    expect(described_class.all.transform_values(&:baseline_gate?)).to eq("debian13" => false, "ubuntu2604" => true) # Debian's weekly builds can't fail it yet (UBI-GATES)
  end

  it "knows support ends and which fleet agent releases install on a family (FR-8.6)" do
    debian = described_class.fetch("debian13")
    expect(debian.supported?(on: Date.new(2028, 8, 31))).to be(true)
    expect(debian.supported?(on: Date.new(2028, 9, 1))).to be(false)
    expect(debian.fleet_agent?("0.4.2")).to be(true)
    expect(debian.fleet_agent?("0.0.9")).to be(false)
    expect(debian.fleet_agent?(nil)).to be(false)
    ubuntu = described_class.fetch("ubuntu2604")
    expect(%w[0.1.1 0.2.0 0.2.1 0.10.0].map { ubuntu.fleet_agent?(_1) }).to eq([ false, true, true, true ])
    expect(ubuntu.with(fleet_agent_since: nil).fleet_agent?("9.9.9")).to be(false)
  end

  it "leaves a guest ID two families share out of the lookup" do
    with_families(valid.merge(debian14: valid[:debian13].merge(label: "Debian 14", release: "14", template: "debian14.pkr.hcl")))
    expect(described_class.by_guest_id).to eq({})
  end

  it "refuses a malformed file, naming the family and what is wrong" do
    {
      { "Bad-Key" => valid[:debian13] } => "the key must be",
      { debian13: valid[:debian13].merge(os: "arch") } => "os must be one of",
      { debian13: valid[:debian13].merge(guest_id: "no spaces") } => "guest_id must be",
      { debian13: valid[:debian13].merge(template: "../x.pkr.hcl") } => "template must be",
      { debian13: valid[:debian13].merge(template: "a/b/x.pkr.hcl") } => "template must be",
      { debian13: valid[:debian13].merge(enabled: "yes") } => "enabled must be",
      { debian13: valid[:debian13].merge(support_ends: "soon") } => "support_ends must be a date",
      { debian13: valid[:debian13].merge(fleet_agent_since: "latest") } => "fleet_agent_since must be",
      { debian13: valid[:debian13].merge(free_needed_gb: "8 GB") } => "free_needed_gb must be",
      { debian13: valid[:debian13].except(:free_needed_gb) } => "free_needed_gb must be",
      { debian13: valid[:debian13].except(:baseline_gate) } => "baseline_gate must be true or false",
      { debian13: valid[:debian13].merge(label: " ") } => "label and release are required"
    }.each do |families, message|
      with_families(families)
      expect { described_class.all }.to raise_error(ArgumentError, /#{Regexp.escape(message)}/)
    end
    with_families({})
    expect { described_class.all }.to raise_error(ArgumentError, "config/image_families.yml has no families")
    with_families(valid.transform_values { _1.merge(support_ends: "2028-08-31") })
    expect(described_class.fetch("debian13").support_ends).to eq(Date.new(2028, 8, 31))
  end

  it "has a template in images/ for each family, alone in its folder, as Packer builds every one there (checked here: the console's image has no images/ folder)" do
    described_class.all.each_value do |family|
      template = Rails.root.join("../images", family.template)
      expect(template.dirname.glob("*.pkr.hcl")).to eq([ template ])
      expect(template.read).to match(/variable "guest_id" \{[^}]*default     = "#{family.guest_id}"/)
    end
  end

  it "checks at boot that no enabled family is one the worker can't build yet, and that no family in use was removed" do
    expect { described_class.check! }.not_to raise_error
    stub_const("ImageFamilies::BUILDS", %w[debian])
    with_families(valid.merge(ubuntu2604: valid[:debian13].merge(label: "Ubuntu 26.04 LTS", os: "ubuntu", release: "26.04", template: "ubuntu2604/ubuntu2604.pkr.hcl")))
    expect { described_class.check! }.to raise_error(ArgumentError, /ubuntu2604: ubuntu images can't be built yet, so it can't be enabled/)
    described_class.reset!
    allow(Rails.configuration.x).to receive(:image_families).and_call_original
    stub_const("ImageFamilies::BUILDS", %w[debian ubuntu])
    Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", family: "debian12")
    expect { described_class.check! }.to raise_error(ArgumentError, /no longer has debian12, which images or instances still use/)
  end

  it "checks only the file before the database exists" do
    allow(Image).to receive(:distinct).and_raise(ActiveRecord::NoDatabaseError)
    expect(described_class.check!).to be_nil
  end
end
