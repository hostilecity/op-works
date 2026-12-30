require "rails_helper"

# The second factor (FR-S.2, ADR 0006; ported from Fleet Security) with its numbers: the step-up check, setting up,
# new recovery codes, and the console reset.
RSpec.describe SecondFactors do
  let(:now) { Time.zone.parse("2026-11-08 14:00:10 UTC") }
  let(:operator) { create(:operator) }
  let(:operator_session) { OperatorSession.start!(operator, now:).first }
  let!(:enrolment) { enrol_second_factor(operator, now:) }
  let(:secret) { enrolment.first }
  let(:recovery_codes) { enrolment.last }
  let(:factor) { operator.reload.second_factor }

  # fresh: for a purpose that always needs a new code.
  def step_up(code, at: now, fresh: false, purpose: fresh ? "delete_volume" : "approve", session: operator_session)
    described_class.step_up(operator_session: session, code:, purpose:, now: at)
  end

  describe "which purposes need a new code every time (owner, 2026-12-22)" do
    it "asks always for exactly these, and once a session for the rest" do
      expect(described_class::ALWAYS_ASKED).to contain_exactly("remove_ssh_key", "delete_volume", "replace_database", "remove_access_protection", "change_integration", "replace_second_factor", "replace_recovery_codes")
      expect(described_class::ONCE_A_SESSION).to contain_exactly("approve", "resume_move", "abandon_move", "change_service_secret", "upgrade_postgres", "promote_image", "change_host_capacity", "skip_rebuild_backup", "reboot_instance", "stop_instance", "start_instance", "change_maintenance", "show_container_logs", "add_ssh_key")
      step_up(totp_code(secret, at: now))
      asked = described_class::PURPOSES.keys.select { step_up(nil, purpose: _1, at: now + 1.minute).status == :code_required }
      expect(asked).to match_array(described_class::ALWAYS_ASKED)
    end

    it "stops the app as it loads when a purpose is on neither list" do
      expect { described_class.check_lists!(%w[approve brand_new]) }.to raise_error(ArgumentError, "list each second factor purpose once, in ALWAYS_ASKED or ONCE_A_SESSION: brand_new")
      expect { described_class.check_lists! }.not_to raise_error
    end
  end

  describe "the step-up check" do
    it "accepts a current code, which counts for 8 hours in this session" do
      result = step_up(totp_code(secret, at: now))
      expect(result).to have_attributes(status: :passed, valid_until: now + 8.hours, recovery: nil)
      expect(operator_session.reload.second_factor_valid_until).to eq(now + 8.hours)
      expect(factor).to have_attributes(last_used_step: SecondFactors::Totp.step_at(now), last_accepted_at: now)
    end

    it "passes for 8 hours without a code, isn't extended by use, and asks again after them" do
      step_up(totp_code(secret, at: now))
      expect(step_up(nil, at: now + 4.hours)).to have_attributes(status: :passed, valid_until: now + 8.hours)
      expect(step_up(nil, at: now + 8.hours - 1.second)).to have_attributes(status: :passed, valid_until: now + 8.hours)
      expect(step_up(nil, at: now + 8.hours).status).to eq(:code_required)
    end

    # The release before this one accepted codes for 5 minutes, and may still do so while this one starts.
    it "doesn't count a code the release before accepted" do
      operator_session.update!(second_factor_passed_at: now)
      expect(step_up(nil, at: now + 1.minute).status).to eq(:code_required)
    end

    it "asks again at once after Ask again now, in this session only" do
      other = OperatorSession.start!(operator, now:).first
      step_up(totp_code(secret, at: now))
      step_up(totp_code(secret, at: now + 30.seconds), session: other, at: now + 30.seconds)
      described_class.ask_again!(operator_session)
      expect(step_up(nil, at: now + 1.minute).status).to eq(:code_required)
      expect(step_up(nil, at: now + 1.minute, session: other).status).to eq(:passed)
    end

    it "asks for a code when none was accepted, or when the purpose always needs a new one" do
      expect(step_up(nil).status).to eq(:code_required)
      expect(step_up("").status).to eq(:code_required)
      step_up(totp_code(secret, at: now))
      expect(step_up(nil, at: now + 1.minute, fresh: true).status).to eq(:code_required)
      expect(step_up(totp_code(secret, at: now + 1.minute), at: now + 1.minute, fresh: true).status).to eq(:passed)
    end

    it "counts a code only in the session that gave it" do
      other = OperatorSession.start!(operator, now:).first
      step_up(totp_code(secret, at: now))
      expect(step_up(nil, session: other).status).to eq(:code_required)
    end

    it "refuses an operator with no second factor" do
      stranger = create(:operator)
      session = OperatorSession.start!(stranger, now:).first
      expect(step_up("123456", session:).status).to eq(:not_enrolled)
      expect(step_up(nil, session:).status).to eq(:not_enrolled)
    end

    it "accepts a code once: the same code again, or one for an earlier step, is refused as reused" do
      code = totp_code(secret, at: now)
      step_up(code)
      reused = step_up(code, at: now + 1.second, fresh: true)
      expect(reused).to have_attributes(status: :reused, attempts_left: 4)
      expect(step_up(totp_code(secret, at: now, offset: -1), at: now + 2.seconds, fresh: true).status).to eq(:reused)
      expect(step_up(totp_code(secret, at: now + 30.seconds), at: now + 30.seconds, fresh: true).status).to eq(:passed)
    end

    it "allows one step of drift either side, not two" do
      expect(step_up(totp_code(secret, at: now, offset: 2)).status).to eq(:wrong)
      expect(step_up(totp_code(secret, at: now, offset: -2)).status).to eq(:wrong)
      expect(step_up(totp_code(secret, at: now, offset: 1)).status).to eq(:passed)
      expect(factor.last_used_step).to eq(SecondFactors::Totp.step_at(now) + 1)
    end

    it "locks after 5 wrong codes in 15 minutes per operator, in every session, for 15 minutes" do
      other = OperatorSession.start!(operator, now:).first
      results = [ step_up("000000"), step_up("111111", session: other), step_up("nonsense"), step_up("ZZZZZ-ZZZZZ", session: other) ]
      expect(results.map(&:status)).to eq(%i[wrong wrong wrong wrong])
      expect(results.map(&:attempts_left)).to eq([ 4, 3, 2, 1 ])

      locked = step_up("222222", at: now + 14.minutes)
      expect(locked).to have_attributes(status: :locked, locked_until: now + 29.minutes)
      expect(step_up(totp_code(secret, at: now + 15.minutes), at: now + 15.minutes)).to have_attributes(status: :locked)
      expect(step_up(recovery_codes.first, at: now + 16.minutes, session: other).status).to eq(:locked)
      expect(step_up(nil, at: now + 20.minutes)).to have_attributes(status: :locked, locked_until: now + 29.minutes)
      expect(step_up(totp_code(secret, at: now + 29.minutes), at: now + 29.minutes).status).to eq(:passed)

      expect(recovery_codes.map { |code| SecondFactors::RecoveryCodes.find_unused(factor, code) }).to all(be_present) # the lock spent none
    end

    it "holds a lock even inside the 8 hours" do
      step_up(totp_code(secret, at: now))
      5.times { |i| step_up("00000#{i}", at: now + 1.minute, fresh: true) }
      expect(step_up(nil, at: now + 2.minutes).status).to eq(:locked)
    end

    it "counts wrong codes over 15 minutes from the first, then starts again; a right code clears the count" do
      4.times { step_up("000000") }
      expect(step_up("000000", at: now + 15.minutes)).to have_attributes(status: :wrong, attempts_left: 4)
      step_up(totp_code(secret, at: now + 16.minutes), at: now + 16.minutes)
      expect(factor).to have_attributes(failed_attempts: 0, failures_started_at: nil, locked_until: nil)
    end

    it "accepts each recovery code once, in any spelling" do
      code = recovery_codes.first
      typed = SecondFactors::RecoveryCodes.display(code).downcase.sub("-", " - ")
      result = step_up(typed)
      expect(result).to have_attributes(status: :passed, recovery: true, codes_left: 9)
      expect(step_up(code, fresh: true).status).to eq(:wrong)
      expect(factor.last_used_step).to be_nil # a recovery code is not a TOTP step
    end

    it "accepts a code typed with the spaces or hyphen an app shows, as setting up does" do
      code = totp_code(secret, at: now)
      expect(step_up(" #{code[0, 3]} #{code[3, 3]} ").status).to eq(:passed)
      expect(step_up("#{code[0, 3]}-#{code[3, 3]}", fresh: true).status).to eq(:reused) # the same code, so accepted once
    end

    it "rejects an unknown purpose" do
      expect { step_up("123456", purpose: "anything") }.to raise_error(ArgumentError, /unknown second factor purpose/)
    end

    it "keeps the key encrypted and recovery codes as HMACs in the database" do
      raw = SecondFactor.connection.select_one("SELECT secret FROM second_factors WHERE id = #{factor.id}")["secret"]
      expect(raw).not_to include(secret)
      expect(JSON.parse(raw)).to include("p", "h") # Active Record encryption's envelope
      expect(factor.secret).to eq(secret)
      digests = factor.recovery_codes.pluck(:code_digest)
      expect(digests.size).to eq(10)
      expect(digests).to all(match(/\A\h{64}\z/))
      expect(digests).not_to include(*recovery_codes)
      expect(digests).not_to include(*recovery_codes.map { |code| Digest::SHA256.hexdigest(code) })
    end
  end

  describe "setting up" do
    let(:newcomer) { create(:operator) }
    let(:newcomer_session) { OperatorSession.start!(newcomer, now:).first }
    let(:enrolment) { [ nil, nil ] } # the operator above is not needed here

    it "needs a fresh Google sign-in, shows a new key each time, and turns the factor on with the first code" do
      first = described_class.begin_enrolment!(newcomer_session, now: now + 1.minute)
      second = described_class.begin_enrolment!(newcomer_session, now: now + 2.minutes)
      expect(second).not_to eq(first)
      expect(described_class.complete_enrolment!(newcomer_session, totp_code(first, at: now + 2.minutes), now: now + 2.minutes)).to eq([ :wrong, nil ])

      status, codes = described_class.complete_enrolment!(newcomer_session, totp_code(second, at: now + 3.minutes), now: now + 3.minutes)
      expect(status).to eq(:enrolled)
      expect(codes.size).to eq(10)
      expect(codes).to all(match(SecondFactors::RecoveryCodes::FORMAT))
      expect(newcomer.reload.second_factor).to have_attributes(secret: second, enrolled_at: now + 3.minutes, last_used_step: SecondFactors::Totp.step_at(now + 3.minutes))
      expect(newcomer_session.reload).to have_attributes(pending_second_factor_secret: nil, second_factor_valid_until: now + 3.minutes + 8.hours)
    end

    it "keeps the pending key encrypted on the session" do
      key = described_class.begin_enrolment!(newcomer_session, now:)
      raw = OperatorSession.connection.select_one("SELECT pending_second_factor_secret FROM operator_sessions WHERE id = #{newcomer_session.id}").values.first
      expect(raw).not_to include(key)
    end

    it "runs out 10 minutes after the Google sign-in" do
      expect(described_class.begin_enrolment!(newcomer_session, now: now + 10.minutes)).to be_nil
      key = described_class.begin_enrolment!(newcomer_session, now: now + 9.minutes)
      expect(described_class.complete_enrolment!(newcomer_session, totp_code(key, at: now + 10.minutes), now: now + 10.minutes)).to eq([ :expired, nil ])
      expect(newcomer.reload.second_factor).to be_nil
    end

    it "has nothing to check without a key shown in this session" do
      expect(described_class.complete_enrolment!(newcomer_session, "123456", now:)).to eq([ :expired, nil ])
    end
  end

  describe "moving to a new phone" do
    def approve_with_code(at:)
      result = step_up(totp_code(secret, at:), at:, purpose: "replace_second_factor")
      described_class.approve_replacement!(operator_session, now: at) if result.passed?
      result
    end

    it "needs its own approved code as well as the fresh sign-in, then replaces the key and codes and ends other sessions' state" do
      other = OperatorSession.start!(operator, now:).first
      described_class.step_up(operator_session: other, code: totp_code(secret, at: now), purpose: "approve", now:)

      approve_with_code(at: now + 30.seconds)
      key = described_class.begin_enrolment!(operator_session, now: now + 1.minute)
      status, codes = described_class.complete_enrolment!(operator_session, totp_code(key, at: now + 2.minutes), now: now + 2.minutes)

      expect(status).to eq(:replaced)
      expect(factor.secret).to eq(key)
      expect(SecondFactors::RecoveryCodes.find_unused(factor, recovery_codes.first)).to be_nil
      expect(SecondFactors::RecoveryCodes.find_unused(factor, codes.first)).to be_present
      expect(other.reload.second_factor_valid_until).to be_nil
      expect(operator_session.reload).to have_attributes(second_factor_replacement_approved_at: nil, pending_second_factor_secret: nil, second_factor_valid_until: now + 2.minutes + 8.hours)
      expect(step_up(totp_code(secret, at: now + 3.minutes), at: now + 3.minutes, fresh: true).status).to eq(:wrong) # the old app stops working
    end

    it "is not started by a code accepted for something else, or by an approval older than 5 minutes" do
      step_up(totp_code(secret, at: now))
      expect(described_class.valid_until(operator_session, now: now + 1.minute)).to eq(now + 8.hours)
      expect(described_class.begin_enrolment!(operator_session, now: now + 1.minute)).to be_nil

      approve_with_code(at: now + 30.seconds)
      expect(described_class.begin_enrolment!(operator_session, now: now + 5.minutes + 30.seconds)).to be_nil
    end

    it "cannot be completed without an approval, so a pending key from before the factor existed does not replace it" do
      described_class.reset!(operator.email)
      key = described_class.begin_enrolment!(operator_session, now:)
      enrol_second_factor(operator, now:) # another session set one up meanwhile
      expect(described_class.complete_enrolment!(operator_session, totp_code(key, at: now), now:)).to eq([ :expired, nil ])
    end

    it "is refused while the step-up is locked, even after it started, and changes nothing" do
      approve_with_code(at: now)
      key = described_class.begin_enrolment!(operator_session, now: now + 1.minute)
      5.times { |i| step_up("00000#{i}", at: now + 1.minute, fresh: true) } # from another browser, say
      expect(described_class.begin_enrolment!(operator_session, now: now + 2.minutes)).to be_nil
      expect(described_class.complete_enrolment!(operator_session, totp_code(key, at: now + 2.minutes), now: now + 2.minutes)).to eq([ :locked, nil ])
      expect(factor).to have_attributes(secret:, failed_attempts: 5)
      expect(SecondFactors::RecoveryCodes.find_unused(factor, recovery_codes.first)).to be_present
    end

    it "makes a code that a replacement cleared unusable, even for a request that read it before" do
      other = OperatorSession.start!(operator, now:).first
      described_class.step_up(operator_session: other, code: totp_code(secret, at: now), purpose: "approve", now:)
      stale = OperatorSession.find(other.id) # loaded while the code counted
      expect(stale.second_factor_valid_until).to be_present

      approve_with_code(at: now + 30.seconds)
      key = described_class.begin_enrolment!(operator_session, now: now + 1.minute)
      described_class.complete_enrolment!(operator_session, totp_code(key, at: now + 1.minute), now: now + 1.minute)

      expect(described_class.step_up(operator_session: stale, code: nil, purpose: "approve", now: now + 2.minutes).status).to eq(:code_required)
    end
  end

  it "makes new recovery codes in place of the old ones" do
    codes = described_class.replace_recovery_codes!(operator, now:)
    expect(codes.size).to eq(10)
    expect(factor.recovery_codes.count).to eq(10)
    expect(SecondFactors::RecoveryCodes.find_unused(factor, recovery_codes.first)).to be_nil
  end

  describe ".reset! (the console reset)" do
    it "removes the factor and its codes, and ends every accepted code and pending key" do
      step_up(totp_code(secret, at: now))
      described_class.reset!(" #{operator.email.upcase} ")
      expect(SecondFactor.count).to eq(0)
      expect(SecondFactorRecoveryCode.count).to eq(0)
      expect(operator_session.reload.second_factor_valid_until).to be_nil
      expect(step_up("123456").status).to eq(:not_enrolled)
    end

    it "resets the operator who signed in last when one email has had two Google accounts" do
      stale = create(:operator, email: "twice@example.com", last_signed_in_at: now - 30.days)
      live = create(:operator, email: "twice@example.com", last_signed_in_at: now - 1.day)
      enrol_second_factor(live)
      expect(described_class.reset!("Twice@Example.com")).to eq(live)
      expect(live.reload.second_factor).to be_nil
      expect(stale.reload.second_factor).to be_nil # it never had one; nothing else touched
    end

    it "says when there is nothing to reset" do
      expect { described_class.reset!("nobody@example.com") }.to raise_error(SecondFactors::NotEnrolled, /no operator has signed in/)
      described_class.reset!(operator.email)
      expect { described_class.reset!(operator.email) }.to raise_error(SecondFactors::NotEnrolled, /has no second factor/)
    end
  end
end
