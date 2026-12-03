require "rails_helper"

# Every audit event commits with its change, and only with it (FR-S.4, review R70-1). These examples run outside the
# test transaction, as the console tasks and requests do, so a hook that wrote its event outside the change's
# transaction would fail here: Audit.record refuses with no transaction open, and a failure after the event must leave
# neither the change nor the event.
RSpec.describe "Audit events commit with their change" do
  self.use_transactional_tests = false

  let(:now) { Time.zone.parse("2026-12-03 14:00:00 UTC") }

  after do
    delete_committed_audit_events
    [ SecondFactorRecoveryCode, SecondFactor, OperatorSession, Operator, OperatorAllowlistEntry ].each(&:delete_all)
  end

  # A failure right after the event is written, inside the same transaction.
  def fail_after_record
    allow(Audit).to receive(:record).and_wrap_original do |original, **args|
      original.call(**args)
      raise "failed after recording"
    end
  end

  it "refuses to record with no transaction open" do
    expect { Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::OPERATOR_ALLOWED) }.to raise_error(Audit::NotInTransaction)
    expect(AuditEvent.count).to eq(0)
  end

  describe "the allowlist" do
    it "commits the entry and its event together" do
      OperatorAllowlistEntry.allow!("a@example.com")
      expect(OperatorAllowlistEntry.pluck(:email)).to eq([ "a@example.com" ])
      expect(AuditEvent.pluck(:action)).to eq([ "operator.allowed" ])

      OperatorAllowlistEntry.disallow!("a@example.com")
      expect(OperatorAllowlistEntry.count).to eq(0)
      expect(AuditEvent.pluck(:action)).to eq(%w[operator.allowed operator.disallowed])
    end

    it "commits neither when something fails after the event" do
      fail_after_record
      expect { OperatorAllowlistEntry.allow!("a@example.com") }.to raise_error("failed after recording")
      expect([ OperatorAllowlistEntry.count, AuditEvent.count ]).to eq([ 0, 0 ])
    end

    it "keeps the entry when removing it fails after the event" do
      OperatorAllowlistEntry.allow!("a@example.com")
      fail_after_record
      expect { OperatorAllowlistEntry.disallow!("a@example.com") }.to raise_error("failed after recording")
      expect([ OperatorAllowlistEntry.count, AuditEvent.count ]).to eq([ 1, 1 ])
    end
  end

  describe "sign-in" do
    before { OperatorAllowlistEntry.allow!("operator@example.com") }

    it "commits the operator and the sign-in event together, or neither" do
      OperatorSignIn.new(google_auth).call
      expect(AuditEvent.where(action: "operator.signed_in").count).to eq(1)

      fail_after_record
      expect { OperatorSignIn.new(google_auth(email: "operator@example.com", name: "Changed")).call }.to raise_error("failed after recording")
      expect(Operator.sole.name).to eq("Example Operator") # the edit rolled back with its event
      expect(AuditEvent.where(action: "operator.signed_in").count).to eq(1)
    end
  end

  describe "the second factor" do
    let(:operator) { create(:operator) }

    it "commits new recovery codes and their event together, or neither" do
      _, old_codes = enrol_second_factor(operator, now:)
      fail_after_record
      expect { SecondFactors.replace_recovery_codes!(operator, now:) }.to raise_error("failed after recording")
      expect(SecondFactorRecoveryCode.pluck(:code_digest)).to match_array(old_codes.map { SecondFactors::RecoveryCodes.digest(_1) })
      expect(AuditEvent.count).to eq(0)
    end

    it "keeps the factor when the reset fails after its event, and commits both when it succeeds" do
      enrol_second_factor(operator, now:)
      fail_after_record
      expect { SecondFactors.reset!(operator.email) }.to raise_error("failed after recording")
      expect([ SecondFactor.count, AuditEvent.count ]).to eq([ 1, 0 ])

      allow(Audit).to receive(:record).and_call_original
      SecondFactors.reset!(operator.email)
      expect([ SecondFactor.count, AuditEvent.pluck(:action) ]).to eq([ 0, [ "second_factor.reset" ] ])
    end

    it "commits a refused step-up's event with its failure counter, so a refusal is never lost" do
      enrol_second_factor(operator, now:)
      session, = OperatorSession.start!(operator, now:)
      result = SecondFactors.step_up(operator_session: session, code: "000000", purpose: "approve", now:)
      expect(result.status).to eq(:wrong)
      # Read on another connection: only committed rows are visible there.
      committed = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { [ SecondFactor.sole.failed_attempts, AuditEvent.pluck(:action) ] }
      end.value
      expect(committed).to eq([ 1, [ "second_factor.step_up_failed" ] ])
    end
  end
end
