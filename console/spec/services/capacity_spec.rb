require "rails_helper"

# The capacity check (P2-SIZES, FR-2.1): refused over a total with the numbers, a warning past 80%.
RSpec.describe Capacity do
  def instance(name, **attributes)
    Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true, **attributes)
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

  it "still takes a request that shrinks or doesn't touch a resource already over its total (review R86-1)" do
    over = described_class.new(host: HostCapacity.new(vcpus: 6, memory_gb: 32, disk_gb: 500))
    expect(over.usage.first).to have_attributes(reserved: 8, percent: 133, warn?: true)
    shrink = over.check(vcpus: 2, memory_gb: 0, disk_gb: 0, releasing: { vcpus: 4 })
    expect(shrink.status).to eq(:fits)
    expect(shrink.messages.first).to start_with("Frees 2 vCPU: vCPU 6 of 6")
    expect(over.check(vcpus: 0, memory_gb: 1, disk_gb: 0).status).to eq(:fits)
    expect(over.check(vcpus: 1, memory_gb: 1, disk_gb: 0).messages).to eq([ "Adds 1 vCPU, 1 GB memory.", "vCPU would need 9: 8 reserved + 1 requested, over the host's 6 by 3." ])
    expect(over.check(vcpus: 0, memory_gb: 0, disk_gb: 0).messages.first).to start_with("Adds nothing:")
    expect(described_class.new(host:).check(vcpus: 1, memory_gb: 0, disk_gb: 10, releasing: { memory_gb: 2 }).messages.first).to start_with("Adds 1 vCPU, 10 GB disk; frees 2 GB memory:")
  end

  # QA-VOLUME-CAPACITY. Two roots have one file while it moves from one to the other.
  it "counts every current volume's file once, attached or not, at the larger of its declared and recorded size" do
    volume = lambda do |name, tenant: "legacy/fleet", **attributes|
      Volume.create!(tenant:, name:, address: "vsphere_virtual_disk.#{name}", path: "volumes/a/#{name}.vmdk", observed_at: Time.current, **attributes)
    end
    volume.("grown", declared_gb: 50, recorded_gb: 20, instance_name: "a")
    volume.("failed", declared_gb: 5, recorded_gb: 10, real_gb: 5)
    volume.("new", declared_gb: 7)
    volume.("moving", recorded_gb: 30)
    volume.("moving", tenant: "shop", declared_gb: 30)
    volume.("unknown")
    volume.("gone", declared_gb: 400, removed_at: Time.current)
    capacity = described_class.new(host:)
    expect(capacity.usage.map(&:reserved)).to eq([ 8, 19, 397 ])
    expect(capacity.volume_count).to eq(5)
    expect(capacity.check(vcpus: 0, memory_gb: 0, disk_gb: 104).status).to eq(:refused)
  end

  it "warns past 80% exactly as the meter turns amber, and not at 80% itself (review R86-2)" do
    capacity = described_class.new(host: HostCapacity.new(vcpus: 10, memory_gb: 100, disk_gb: 1000))
    expect(capacity.check(vcpus: 0, memory_gb: 0, disk_gb: 500).status).to eq(:fits) # 800 of 1000: 80%
    expect(capacity.check(vcpus: 0, memory_gb: 0, disk_gb: 501).status).to eq(:warn) # 801: past 80%, though it rounds to 80
    expect(capacity.usage.last.with(reserved: 801)).to have_attributes(percent: 80, warn?: true)
    expect(capacity.usage.last.with(reserved: 800).warn?).to be(false)
  end
end
