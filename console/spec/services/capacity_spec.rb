require "rails_helper"

# The capacity check (P2-SIZES, FR-2.1): refused over a total with the numbers, a warning past 80%.
RSpec.describe Capacity do
  def instance(name, **attributes)
    Instance.create!(project: "fleet", name:, address: "module.#{name}", in_git: true, in_state: true, **attributes)
  end

  let(:host) { HostCapacity.new(vcpus: 16, memory_gb: 32, disk_gb: 500) }

  before do
    instance("a", num_cpus: 4, memory_mb: 9728, disk_gb: 150) # 9.5 GB
    instance("b", num_cpus: 4, memory_mb: 9728, disk_gb: 150, power_state: "off")
    instance("unknown") # no size yet: counts nothing
  end

  it "refuses every request until the host's totals are set" do
    result = described_class.new(host: nil).check(vcpus: 1, memory_gb: 1, disk_gb: 1)
    expect(result).to have_attributes(status: :unset, allowed?: false)
    expect(described_class.new(host: nil).usage.map(&:total)).to eq([ nil, nil, nil ])
    expect(described_class.new(host: nil).usage.map(&:percent)).to eq([ nil, nil, nil ])
  end

  it "fits, warns past 80% and refuses past a total, with the numbers" do
    capacity = described_class.new(host:)
    expect(capacity.usage.map { [ _1.reserved, _1.percent ] }).to eq([ [ 8, 50 ], [ 19, 59 ], [ 300, 60 ] ])
    expect(capacity.check(vcpus: 1, memory_gb: 2, disk_gb: 40)).to have_attributes(status: :fits, allowed?: true,
      messages: [ "Adds 1 vCPU, 2 GB memory, 40 GB disk: vCPU 9 of 16, memory 21 of 32 GB, disk 340 of 500 GB." ])
    expect(capacity.check(vcpus: 4, memory_gb: 8, disk_gb: 80)).to have_attributes(status: :warn, allowed?: true,
      messages: [ "Adds 4 vCPU, 8 GB memory, 80 GB disk.", "Memory would reach 27 of 32 GB (84%)." ])
    expect(capacity.check(vcpus: 4, memory_gb: 16, disk_gb: 80)).to have_attributes(status: :refused, allowed?: false,
      messages: [ "Adds 4 vCPU, 16 GB memory, 80 GB disk.", "Memory would need 35 GB: 19 reserved + 16 requested, over the host's 32 GB by 3 GB." ])
    exact = capacity.check(vcpus: 8, memory_gb: 13, disk_gb: 200)
    expect(exact.status).to eq(:warn) # reaching a total exactly fits
  end

  it "takes back what a resize releases" do
    capacity = described_class.new(host:)
    expect(capacity.check(vcpus: 10, memory_gb: 2, disk_gb: 0, releasing: { vcpus: 4 }).status).to eq(:warn)
    expect(capacity.check(vcpus: 10, memory_gb: 2, disk_gb: 0).messages.last).to eq("vCPU would need 18: 8 reserved + 10 requested, over the host's 16 by 2.")
  end
end
