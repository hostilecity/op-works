require "rails_helper"

# Which instances are drifted (P1-DRIFT): the SQL scope P1-OVERVIEW counts agrees with drifted? (review R79-11).
RSpec.describe Instance do
  def instance(name, **attributes) = Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true, **attributes)

  it "counts setting drift, an instance missing from git or state, and never a removed one" do
    instance("calm")
    instance("changed", drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    instance("newbox", in_state: false)
    instance("orphan", in_git: false)
    instance("gone", in_git: false, removed_at: Time.current)
    expect(described_class.drifted.pluck(:name)).to contain_exactly("changed", "newbox", "orphan")
    expect(described_class.current.select(&:drifted?).map(&:name)).to contain_exactly("changed", "newbox", "orphan")
    expect(described_class.find_by!(name: "changed").drift_of("outside").size).to eq(1)
    expect(described_class.find_by!(name: "changed").drift_of("unapplied")).to eq([])
  end
end
