require "rails_helper"

# Memory as Instances shows it (INSTANCES-TABLE, FR-1.2): GB to one place, whole when it rounds so, nil when unknown.
RSpec.describe Instance do
  it "reads memory in GB to one place, whole when it rounds so" do
    expect([ 1000, 1536, 4096 ].map { described_class.new(memory_mb: _1).memory_gb }).to eq([ 1, 1.5, 4 ])
    expect(described_class.new(memory_mb: 1000).memory_gb).to be_an(Integer)
  end

  it "has no memory in GB, and no size, when memory isn't known" do
    vm = described_class.new(num_cpus: 2, memory_mb: nil, disk_gb: 40)
    expect(vm.memory_gb).to be_nil
    expect(vm.size).to be_nil
  end
end
