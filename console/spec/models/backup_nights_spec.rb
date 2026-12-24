require "rails_helper"

# The last 14 nights' backups on an instance's Overview (NEW-LOOK), only from what backup checks recorded.
RSpec.describe BackupNights do
  let(:instance) { Instance.new(tenant: "shop", name: "db-1") }

  def check!(state, at, last_backup_at = nil, name: "db-1", kind: "status") = BackupCheck.create!(tenant: "shop", name:, kind:, state:, checked_at: at, last_backup_at:)

  def on(day, hour = 6) = Time.utc(2026, 12, day, hour)

  def nights = described_class.new(instance, now: on(24, 9))

  it "marks each night by what was recorded, and none it wasn't" do
    expect(nights.states).to eq([ nil ] * 14)
    expect(nights.words).to eq("Last 14 nights: 14 with nothing recorded")
    check!("ok", on(20), on(20, 2))
    check!("failed", on(21)) # the check itself failed: nothing is known of that night
    check!("problem", on(22), on(20, 2))
    check!("ok", on(22, 9), on(22, 8)) # put right the same day
    check!("problem", on(23), on(22, 8))
    expect(nights.states).to eq([ nil ] * 10 + [ :ok, nil, :ok, :bad ]) # to the 23rd: today isn't checked yet
    expect(nights.words).to eq("Last 14 nights: 2 with a backup, 1 with a problem, 11 with nothing recorded")
    check!("ok", on(24), on(24, 2))
    expect(nights.states.last(5)).to eq([ :ok, nil, :ok, :bad, :ok ])
  end

  it "reads only this instance's own backup checks" do
    check!("ok", on(23), on(23, 2), name: "db-2")
    check!("failed", on(23), kind: "restore_test")
    expect(nights.states).to eq([ nil ] * 14)
  end
end
