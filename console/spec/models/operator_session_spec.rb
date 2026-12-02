require "rails_helper"

# Server-side sessions (P1-ACCESS): what start! clears, and when a session stops working.
RSpec.describe OperatorSession do
  let(:now) { Time.zone.parse("2026-12-02 14:00 UTC") }
  let(:operator) { create(:operator) }

  it "clears the operator's revoked sessions and those past their absolute lifetime at the next start, and keeps live ones" do
    start = ->(who, at) { travel_to(at) { described_class.start!(who).first } } # created_at is the clock's
    expired = start.(operator, now - described_class.absolute_timeout - 1.minute)
    other_operator = start.(create(:operator), now - 1.day - described_class.absolute_timeout)
    revoked = start.(operator, now - 1.hour)
    revoked.revoke!(now - 30.minutes)
    live = start.(operator, now - 1.hour)

    fresh = start.(operator, now)
    expect(described_class.where(operator:).pluck(:id)).to contain_exactly(live.id, fresh.id)
    expect(described_class.exists?(other_operator.id)).to be(true) # only this operator's are cleared
    expect([ revoked, expired ].map { |s| described_class.exists?(s.id) }).to eq([ false, false ])
  end

  it "authenticates a live token only, and not once the operator leaves the allowlist" do
    OperatorAllowlistEntry.allow!(operator.email)
    record, token = described_class.start!(operator, now:)
    expect(described_class.authenticate(token, now: now + 1.minute)).to eq(record)
    expect(described_class.authenticate("wrong", now:)).to be_nil
    expect(described_class.authenticate(nil, now:)).to be_nil
    expect(described_class.authenticate(token, now: now + described_class.idle_timeout + 1.minute)).to be_nil
    OperatorAllowlistEntry.disallow!(operator.email)
    expect(described_class.authenticate(token, now: now + 1.minute)).to be_nil
  end
end
