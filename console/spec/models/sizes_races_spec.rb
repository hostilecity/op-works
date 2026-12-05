require "rails_helper"

# Two saves at once (review R86-3, R86-4): the database's unique indexes decide, and neither shows a 500.
RSpec.describe "Sizes and capacity under concurrent saves" do
  let(:operator) { Operator.create!(email: "operator@example.com", google_uid: "1") }

  it "lets a first save of the host's totals that loses the race retry and update the row the other made" do
    HostCapacity.create!(vcpus: 8, memory_gb: 16, disk_gb: 100, set_by_label: "other@example.com") # the other save, committed after this one looked
    looked = false
    allow(HostCapacity).to receive(:lock).and_wrap_original do |original|
      next original.call if looked

      looked = true
      original.call.none # this save's first look, before the other's row existed
    end
    expect(HostCapacity.set!({ vcpus: 16, memory_gb: 32, disk_gb: 500 }, actor: operator)).to be(true)
    expect(HostCapacity.sole).to have_attributes(vcpus: 16, set_by_label: operator.email)
    expect(AuditEvent.where(action: "host_capacity.changed").sole.changeset).to eq("vcpus" => [ 8, 16 ], "memory_gb" => [ 16, 32 ], "disk_gb" => [ 100, 500 ])
  end

  it "gives up on a second clash instead of retrying forever" do
    allow(HostCapacity).to receive(:lock).and_return(HostCapacity.none)
    HostCapacity.create!(vcpus: 8, memory_gb: 16, disk_gb: 100, set_by_label: "other@example.com")
    expect { HostCapacity.set!({ vcpus: 16, memory_gb: 32, disk_gb: 500 }, actor: operator) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "reads a name taken between the check and the save as already used" do
    InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40)
    allow_any_instance_of(ActiveRecord::Validations::UniquenessValidator).to receive(:validate_each) # the other save passed the check too
    expect { InstanceType.add!({ name: "small", vcpus: 1, memory_gb: 2, disk_gb: 40 }, actor: operator) }.to raise_error(ActiveRecord::RecordInvalid) { |error|
      expect(error.record.errors[:name]).to eq([ "is already used" ])
    }
    large = InstanceType.create!(name: "Large", vcpus: 4, memory_gb: 8, disk_gb: 80)
    expect { large.change!({ name: "SMALL" }, actor: operator) }.to raise_error(ActiveRecord::RecordInvalid, /already used/)
    expect(AuditEvent.where("action LIKE 'instance_type.%'")).to be_empty
  end
end
