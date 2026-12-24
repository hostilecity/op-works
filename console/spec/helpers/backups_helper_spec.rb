require "rails_helper"

# The last two weeks of backup checks as nights (NEW-LOOK).
RSpec.describe BackupsHelper do
  let(:db) { Instance.new(tenant: "shop", name: "db-1") }
  let(:now) { Time.utc(2026, 12, 24, 9) }

  def checked(state, at, name: "db-1", kind: "status") = BackupCheck.create!(tenant: "shop", name:, kind:, state:, checked_at: at)

  it "takes each day's last check, oldest first, of this instance alone, and says nothing without one" do
    expect(helper.backup_nights(db, now:)).to be_nil
    checked("waiting", now)
    expect(helper.backup_nights(db, now:)).to be_nil # nothing due yet
    checked("ok", now - 15.days) # too old
    checked("ok", Time.utc(2026, 12, 11, 0)) # the first of the 14 days
    checked("problem", now - 2.days)
    checked("ok", now - 2.days + 1.hour)
    checked("ok", now - 1.day)
    checked("failed", now - 1.day + 1.hour)
    checked("failed", now - 3.days, kind: "restore_test")
    checked("failed", now - 4.days, name: "db-2")
    expect(helper.backup_nights(db, now:)).to eq([ :ok, *([ nil ] * 10), :ok, :bad, nil ])
    expect(helper.backup_nights_words(helper.backup_nights(db, now:))).to eq("The last 14 days' checks: 2 fine, 1 with a problem")
  end
end
