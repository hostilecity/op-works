require "rails_helper"

# An instance's names through its renames (INSTANCE-RENAME), where one goes back to a name, or another takes it.
RSpec.describe InstanceNames do
  let(:start) { Time.utc(2026, 12, 22) }

  def renamed!(from, to, hours, tenant: "shop")
    ChangeRequest.new(root: tenant, kind: "rename", title: "x", state: "applied", renamed_from: from, rename_step: "done", rename_facts: { "renamed_at" => (start + hours.hours).iso8601(6) }, files: [],
                      target_path: "tf-config/tenants/#{tenant}/instance_#{to}.tf", **ChangeRequest.requested_by(Audit::SYSTEM)).tap { _1.save!(validate: false) }
  end

  def spans(name) = described_class.new.spans("shop", name).map { [ _1.name, _1.after&.id, _1.before&.id ] }

  it "follows an instance there and back, in its tenant alone" do
    away, back = renamed!("a", "b", 1), renamed!("b", "a", 2)
    renamed!("a", "x", 3, tenant: "ci")
    expect(spans("a")).to eq([ [ "a", away.id, nil ], [ "b", nil, back.id ], [ "a", nil, away.id ] ])
    names = described_class.new
    expect([ 0, 1.5, 2.5 ].map { |hours| names.now("shop", "a", since: start, at: start + hours.hours) }).to eq(%w[a b a])
    expect(names.now("shop", "b", since: start + 1.5.hours)).to eq("a")
  end

  it "tells another instance that has the name since from the one that had it" do
    left = renamed!("a", "b", 1)
    renamed!("c", "c", 2) # its DNS name alone
    expect(spans("a")).to eq([ [ "a", left.id, nil ] ])
    expect(spans("b")).to eq([ [ "b", nil, nil ], [ "a", nil, left.id ] ])
    expect(described_class.new.later(%w[a])).to eq(%w[a b])
  end
end
