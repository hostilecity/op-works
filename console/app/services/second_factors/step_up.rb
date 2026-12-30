module SecondFactors
  # One step-up check (FR-S.2, ADR 0006; ported from Fleet Security). See SecondFactors.step_up and SecondFactorRequired.
  #
  # A code is a 6-digit TOTP code for the current 30-second step or one step either side, accepted once (a step at or
  # before the last accepted one is refused as reused), or an unused recovery code. Wrong, reused, and malformed
  # codes count towards the lock: 5 in 15 minutes per operator, not per session, so another browser gets no fresh
  # attempts; then nothing is accepted for 15 minutes. The operator's factor row is locked for the check, so two attempts at once cannot both use one code or both escape
  # the count.
  class StepUp
    MAX_CODE_LENGTH = 32

    def initialize(operator_session:, code:, purpose:, now:)
      raise ArgumentError, "unknown second factor purpose #{purpose.inspect}" unless PURPOSES.key?(purpose.to_s)

      @session = operator_session
      # Spaces and hyphens are how apps and the printed codes group digits ("123 456", "ABCDE-FGHIJ"): not part of a code.
      @code = code.to_s.gsub(/[[:space:]-]/, "")
      @purpose = purpose.to_s
      @now = now
    end

    def call
      SecondFactor.transaction do
        # The factor row lock is shared with setting up, replacing, and resetting, which all take it before they clear
        # what sessions have accepted; the session is read again under it, so a code cleared a moment ago is not used.
        factor = SecondFactor.lock.find_by(operator_id: @session.operator_id)
        next result(:not_enrolled) unless factor

        @session.reload
        locked = factor.locked?(@now)
        # A lock holds even while an accepted code counts: wrong codes may mean someone else is using the session.
        next result(:locked, locked_until: factor.locked_until) if @code.empty? && locked
        valid_until = SecondFactors.valid_until(@session, now: @now)
        next relied_on(valid_until) if valid_until && !locked && !ALWAYS_ASKED.include?(@purpose)
        next result(:code_required) if @code.empty?
        next refuse(factor, :locked) if locked

        kind, match = check(factor)
        kind == :wrong || kind == :reused ? refuse(factor, kind) : accept(factor, kind, match)
      end
    end

    private

    # Passed on a code this session gave earlier, and recorded with when that was (owner, 2026-12-22), as a code typed is.
    def relied_on(valid_until)
      audit(Audit::Actions::SECOND_FACTOR_RELIED_ON, "accepted_at" => (valid_until - SESSION).utc.iso8601)
      result(:passed, valid_until:)
    end

    # [:totp, step], [:recovery, record], [:reused, nil], or [:wrong, nil].
    def check(factor)
      code = @code.first(MAX_CODE_LENGTH)
      if code.match?(/\A\d{#{Totp::DIGITS}}\z/o)
        step = Totp.matching_step(factor.secret, code, now: @now) or return [ :wrong, nil ]
        factor.last_used_step && step <= factor.last_used_step ? [ :reused, nil ] : [ :totp, step ]
      elsif RecoveryCodes.normalize(code).match?(RecoveryCodes::FORMAT)
        record = RecoveryCodes.find_unused(factor, code)
        record ? [ :recovery, record ] : [ :wrong, nil ]
      else
        [ :wrong, nil ]
      end
    end

    def accept(factor, kind, match)
      factor.update!(failed_attempts: 0, failures_started_at: nil, last_accepted_at: @now, **(kind == :totp ? { last_used_step: match } : {}))
      match.update!(used_at: @now) if kind == :recovery
      valid_until = @now + SESSION
      @session.update!(second_factor_valid_until: valid_until)
      audit(Audit::Actions::SECOND_FACTOR_STEP_UP_PASSED, "method" => kind == :totp ? "authenticator app" : "recovery code", "valid_until" => valid_until.utc.iso8601)
      return result(:passed, valid_until:) unless kind == :recovery

      codes_left = factor.recovery_codes.unused.count
      audit(Audit::Actions::SECOND_FACTOR_RECOVERY_CODE_USED, "codes_left" => codes_left)
      result(:passed, valid_until:, recovery: true, codes_left:)
    end

    def refuse(factor, reason)
      if reason == :locked
        audit(Audit::Actions::SECOND_FACTOR_STEP_UP_FAILED, "reason" => "locked", "attempts_left" => 0)
        return result(:locked, locked_until: factor.locked_until)
      end

      if factor.failures_started_at.nil? || factor.failures_started_at <= @now - FAILURE_PERIOD
        factor.assign_attributes(failed_attempts: 1, failures_started_at: @now)
      else
        factor.failed_attempts += 1
      end
      attempts_left = [ MAX_FAILURES - factor.failed_attempts, 0 ].max
      factor.locked_until = @now + LOCK_PERIOD if attempts_left.zero?
      factor.save!
      audit(Audit::Actions::SECOND_FACTOR_STEP_UP_FAILED, "reason" => reason.to_s, "attempts_left" => attempts_left)
      return result(reason, attempts_left:) unless attempts_left.zero?

      audit(Audit::Actions::SECOND_FACTOR_LOCKED, "locked_until" => factor.locked_until.utc.iso8601)
      result(:locked, locked_until: factor.locked_until)
    end

    # Every attempt with a code is recorded, accepted or not, with what it was for (P1-AUDIT), inside the check's
    # transaction: a refusal's counter and its event commit together.
    def audit(action, changes)
      Audit.record(actor: @session.operator, action:, target: @session.operator, changes: { "purpose" => @purpose, **changes })
    end

    def result(status, **fields) = Result.new(status:, purpose: @purpose, **fields)
  end
end
