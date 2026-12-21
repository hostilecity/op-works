require "rails_helper"

# Sizes over time (P5-SIZES, FR-5.5, AC-5.4): series per subject, the 90-day rate, and when a filesystem fills.
RSpec.describe SizeSample do
  let(:now) { Time.utc(2026, 12, 7, 6) }

  def sample(subject, bytes, days_ago, kind: "filesystem", capacity: 100_000, name: "shadetree")
    described_class.create!(tenant: "legacy/shadetree", name:, kind:, subject:, bytes:, capacity: (capacity if kind == "filesystem"), taken_at: now - days_ago.days)
  end

  before { Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true) }

  it "groups an instance's samples in the window by subject, databases first, and works out the rate and the fill date" do
    sample("/", 50_000, 100) # before the window
    sample("/", 60_000, 60)
    sample("/", 90_000, 0)
    sample("shadetree_production", 10, 60, kind: "database")
    sample("shadetree_production", 40, 0, kind: "database")
    database, root = described_class.series_for("legacy/shadetree", "shadetree", now:)
    expect([ database.kind, database.subject, database.change, database.full_at ]).to eq([ "database", "shadetree_production", 30, nil ])
    expect([ root.subject, root.change, root.days, root.rate ]).to eq([ "/", 30_000, 60.0, 500.0 ])
    expect(root.full_at).to eq(now + 20.days)
    expect(described_class.filling(now:).map { [ _1, _2, _3.subject ] }).to eq([ %w[legacy/shadetree shadetree /] ])
  end

  it "counts only the root filesystem as filling: /boot/efi, a separate /var or tmpfs are ignored (owner, 2026-12-19)" do
    %w[/boot/efi /var /run].each do |subject|
      sample(subject, 60_000, 60)
      sample(subject, 95_000, 0)
    end
    sample("/", 10_000, 60)
    sample("/", 10_000, 0)
    expect(described_class.series_for("legacy/shadetree", "shadetree", now:).select { _1.full_at }.map(&:subject)).to eq(%w[/boot/efi /run /var])
    expect(described_class.filling(now:)).to be_empty
  end

  it "counts an attached volume's filesystem at /srv/<name> as filling too, and an unattached or removed one's not (VOLUME-DISKS)" do
    Instance.create!(tenant: "legacy/shadetree", name: "kiosk-3", address: "module.kiosk-3", in_git: true, in_state: true)
    volume = ->(name, **rest) { Volume.create!(tenant: "legacy/shadetree", address: "vsphere_virtual_disk.kiosk-3_#{name}", path: "volumes/kiosk-3/#{name}.vmdk", name:, observed_at: now, declared_gb: 50, **rest) }
    volume.("data", instance_name: "kiosk-3", attached_to: "kiosk-3")
    volume.("logs", instance_name: "kiosk-3", attached_to: "kiosk-3", removed_at: now)
    %w[/srv/data /srv/logs /srv/other].each do |subject|
      sample(subject, 60_000, 60, name: "kiosk-3")
      sample(subject, 95_000, 0, name: "kiosk-3")
    end
    expect(described_class.filling(now:).map { [ _2, _3.subject ] }).to eq([ %w[kiosk-3 /srv/data] ])
    expect(Volume.mounts_by_instance(tenants: [ "legacy/shadetree" ], names: %w[kiosk-3 other])).to eq([ "legacy/shadetree", "kiosk-3" ] => %w[/srv/data])
  end

  it "doesn't guess with under a week of samples, a shrinking filesystem, or no capacity" do
    sample("/", 60_000, 3)
    sample("/", 90_000, 0)
    expect(described_class.series_for("legacy/shadetree", "shadetree", now:).sole).to have_attributes(rate: nil, full_at: nil)
    sample("/srv", 90_000, 30)
    sample("/srv", 80_000, 0)
    expect(described_class.series_for("legacy/shadetree", "shadetree", now:).last).to have_attributes(subject: "/srv", full_at: nil)
    expect(described_class.filling(now:)).to be_empty
    expect(described_class.new(kind: "disk", bytes: -1)).not_to be_valid
  end

  it "leaves out subjects the latest check didn't measure, stale instances, and prunes the window's leftovers (R157-4)" do
    sample("/old", 99_000, 40)
    sample("/old", 99_900, 10) # growing, but not measured by the latest check
    sample("/", 60_000, 60)
    sample("/", 70_000, 0)
    expect(described_class.series_for("legacy/shadetree", "shadetree", now:).map(&:subject)).to eq([ "/" ])
    expect(described_class.filling(now:)).to be_empty
    expect(described_class.filling(now: now + 4.days)).to be_empty # nothing measured within three days
    sample("/", 1, 92)
    expect(described_class.prune!(now:)).to eq(1)
  end
end
