require "rails_helper"

RSpec.describe BackupCheck do
  def from(**details) = described_class.new(details: details.stringify_keys).restores_from

  it "restores from the first whole minute after the oldest backup ended" do
    expect(from(oldest_ended: "2026-11-22T02:41:07Z")).to eq(Time.utc(2026, 11, 22, 2, 42))
    expect(from(oldest_ended: "2026-11-22T02:41:00Z")).to eq(Time.utc(2026, 11, 22, 2, 42)) # it must have ended before
  end

  it "works that end out for a check that has only when it began, and doesn't guess" do
    backup = { "at" => "2026-11-22T02:41:07Z", "type" => "full", "seconds" => 2467 }
    later = { "at" => "2026-11-23T02:06:12Z", "type" => "diff", "seconds" => 372 }
    expect(from(restore_from: "2026-11-22T02:00:00Z", backups: [ later, backup ])).to eq(Time.utc(2026, 11, 22, 2, 42))
    expect([ from(restore_from: "2026-11-22T02:00:00Z", backups: [ later, backup.except("seconds") ]), from(restore_from: "2026-11-22T02:00:00Z"), from, described_class.new.restores_from ]).to all(be_nil)
  end
end
