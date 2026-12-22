require "rails_helper"
require "rake"

# What P1-ACCESS records in the audit log (P1-AUDIT, FR-S.4): sign-ins, allowlist changes and every second-factor event.
RSpec.describe "The audit trail of sign-in and the second factor" do
  let(:now) { Time.zone.parse("2026-12-03 14:00:00 UTC") }

  def events = AuditEvent.order(:id).map { |e| [ e.action, e.actor_type, e.target_label, e.changeset ] }

  describe "allowlist changes" do
    it "records each with its actor and the email before and after; the console tasks act as the system" do
      operator = create(:operator)
      OperatorAllowlistEntry.allow!("a@example.com", actor: operator)
      OperatorAllowlistEntry.disallow!("a@example.com")
      expect(events).to eq([
        [ "operator.allowed", "operator", "a@example.com", { "email" => [ nil, "a@example.com" ] } ],
        [ "operator.disallowed", "system", "a@example.com", { "email" => [ "a@example.com", nil ] } ]
      ])
      expect(OperatorAllowlistEntry.disallow!("nobody@example.com")).to be(false)
      expect(AuditEvent.count).to eq(2) # nothing removed, nothing recorded
    end

    it "records nothing for a refused change" do
      expect { OperatorAllowlistEntry.allow!("not-an-email") }.to raise_error(ActiveRecord::RecordInvalid)
      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "sign-ins", type: :request do
    it "records each sign-in, and a changed name or email with its before and after values" do
      allow_operator("operator@example.com")
      sign_in_with_google(name: "First Name")
      sign_in_with_google(name: "New Name")
      signed_in = AuditEvent.where(action: "operator.signed_in").order(:id)
      expect(signed_in.map(&:changeset)).to eq([ {}, { "name" => [ "First Name", "New Name" ] } ])

      allow_operator("renamed@example.com")
      sign_in_with_google(name: "New Name", email: "renamed@example.com") # the same Google account, a new address
      last = AuditEvent.where(action: "operator.signed_in").order(:id).last
      expect(last.changeset).to eq("email" => [ "operator@example.com", "renamed@example.com" ])
      expect(last.actor_label).to eq("renamed@example.com")
      expect(signed_in.first.actor_label).to eq("operator@example.com") # earlier events keep who it was then
      expect(signed_in.map(&:actor_id).uniq).to eq([ Operator.sole.id ])
      expect(signed_in.map(&:request_id)).to all(be_present)
    end

    it "records nothing for a refused sign-in" do
      sign_in_with_google(email: "stranger@example.com")
      expect(AuditEvent.where(action: "operator.signed_in")).to be_empty
    end
  end

  describe "the second factor" do
    let(:operator) { create(:operator) }
    let(:operator_session) { OperatorSession.start!(operator, now:).first }

    def step_up(code, at: now, fresh: false, purpose: fresh ? "delete_volume" : "approve")
      SecondFactors.step_up(operator_session: operator_session.reload, code:, purpose:, now: at)
    end

    it "records setting up and moving to a new phone, without the key or the codes" do
      operator_session.update!(google_authenticated_at: now)
      secret = SecondFactors.begin_enrolment!(operator_session, now:)
      _, codes = SecondFactors.complete_enrolment!(operator_session, totp_code(secret, at: now), now:)
      operator_session.update!(second_factor_replacement_approved_at: now + 1.minute)
      new_secret = SecondFactors.begin_enrolment!(operator_session, now: now + 1.minute)
      SecondFactors.complete_enrolment!(operator_session, totp_code(new_secret, at: now + 2.minutes), now: now + 2.minutes)

      expect(events).to eq([
        [ "second_factor.enrolled", "operator", operator.email, { "method" => "authenticator app (TOTP)", "codes_issued" => 10 } ],
        [ "second_factor.replaced", "operator", operator.email, { "method" => "authenticator app (TOTP)", "codes_issued" => 10 } ]
      ])
      stored = AuditEvent.all.map { |e| e.attributes.to_json }.join
      expect(stored).not_to include(secret, new_secret, *codes)
    end

    it "records every attempt with a code, with its purpose: passed, refused, a recovery code, and the lock" do
      secret, codes = enrol_second_factor(operator, now:)
      step_up(totp_code(secret, at: now))
      step_up(codes.first, at: now + 1.minute, purpose: "replace_recovery_codes")
      step_up(nil, at: now + 2.minutes) # on the code before it
      5.times { |i| step_up("00000#{i}", at: now + 3.minutes, fresh: true) }
      step_up(totp_code(secret, at: now + 4.minutes), at: now + 4.minutes, fresh: true)

      expect(AuditEvent.order(:id).map { |e| [ e.action, e.changeset ] }).to eq([
        [ "second_factor.step_up_passed", { "purpose" => "approve", "method" => "authenticator app", "valid_until" => "2026-12-03T22:00:00Z" } ],
        [ "second_factor.step_up_passed", { "purpose" => "replace_recovery_codes", "method" => "recovery code", "valid_until" => "2026-12-03T22:01:00Z" } ],
        [ "second_factor.recovery_code_used", { "purpose" => "replace_recovery_codes", "codes_left" => 9 } ],
        [ "second_factor.relied_on", { "purpose" => "approve", "accepted_at" => "2026-12-03T14:01:00Z" } ],
        *(4.downto(1).map { |left| [ "second_factor.step_up_failed", { "purpose" => "delete_volume", "reason" => "wrong", "attempts_left" => left } ] }),
        [ "second_factor.step_up_failed", { "purpose" => "delete_volume", "reason" => "wrong", "attempts_left" => 0 } ],
        [ "second_factor.locked", { "purpose" => "delete_volume", "locked_until" => "2026-12-03T14:18:00Z" } ],
        [ "second_factor.step_up_failed", { "purpose" => "delete_volume", "reason" => "locked", "attempts_left" => 0 } ]
      ])
      expect(AuditEvent.pluck(:actor_id, :target_label).uniq).to eq([ [ operator.id, operator.email ] ])
      expect(AuditEvent.all.map { |e| e.attributes.to_json }.join).not_to include(codes.first, totp_code(secret, at: now))
    end

    it "records a reused code as refused" do
      secret, = enrol_second_factor(operator, now:)
      code = totp_code(secret, at: now)
      step_up(code)
      step_up(code, fresh: true)
      expect(AuditEvent.order(:id).last.changeset).to include("reason" => "reused")
    end

    it "records new recovery codes, and the console reset with the system as actor" do
      enrol_second_factor(operator, now:)
      SecondFactors.replace_recovery_codes!(operator, now:)
      SecondFactors.reset!(operator.email)
      expect(events).to eq([
        [ "second_factor.recovery_codes_replaced", "operator", operator.email, { "codes_issued" => 10 } ],
        [ "second_factor.reset", "system", operator.email, { "second_factor" => [ "authenticator app (TOTP)", nil ], "source" => "bin/rails second_factor:reset on the console instance" } ]
      ])
    end
  end
end
