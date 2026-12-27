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

  it "takes it from the last check that finished, past any that couldn't, and from no older one" do
    check = ->(state, at, **details) { described_class.create!(tenant: "legacy/fleet", name: "db-1", kind: "status", state:, checked_at: at, details: details.stringify_keys) }
    known = -> { described_class.restores_from("legacy/fleet", "db-1") }
    expect(known.()).to be_nil
    check.("ok", 3.days.ago, oldest_ended: "2026-11-22T02:41:07Z")
    2.times { check.("failed", (2 - _1).days.ago) }
    described_class.create!(tenant: "legacy/fleet", name: "db-1", kind: "restore_test", state: "ok", checked_at: 1.hour.ago)
    expect(known.()).to eq(Time.utc(2026, 11, 22, 2, 42))
    check.("waiting", 1.minute.ago) # a repository with no backup now
    expect(known.()).to be_nil
  end
end
