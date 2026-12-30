# Your second factor, on Your account (FR-S.2, ADR 0006, P1-ACCESS; mockup account.html), as in Fleet Security.
# Each operator sees and sets up only their own. Setting up is three steps: a fresh Google sign-in, scanning a key
# shown once, and checking one code; the factor is on before the 10 recovery codes are shown. Moving to a new
# phone first asks for a code from the current authenticator or a recovery code. Nothing here removes a factor.
#
# Every page here is served with no-store, and the pages that show a key or codes are kept out of Turbo's cache.
class SecondFactorsController < ApplicationController
  before_action { response.headers["Cache-Control"] = "no-store" }
  before_action :load_factor

  def show
    return unless @factor

    @codes = @factor.recovery_codes.to_a
    @last_recovery_use = @codes.filter_map(&:used_at).max
  end

  # The time zone they see times in (LOCAL-TIME).
  def change_time_zone
    return redirect_to(account_path, notice: "Times are now shown in #{TimeZones.label(current_operator.time_zone)}.") if current_operator.update(time_zone: params[:time_zone].to_s)

    redirect_to account_path(dialog: "time_zone"), alert: "The time zone wasn't changed: choose one of the list."
  end

  # Step by step: the current code (moving to a new phone), the Google sign-in, then the key. Showing the key
  # again makes a new one, so a key is shown only once.
  def setup
    now = Time.current
    @step = if @factor && (@factor.locked?(now) || !SecondFactors.replacement_approved?(Current.operator_session, now:)) then :replace
    elsif !SecondFactors.fresh_sign_in?(Current.operator_session, now:) then :reauth
    else :scan
    end
    @secret = SecondFactors.begin_enrolment!(Current.operator_session, now:) if @step == :scan
  end

  # Moving to a new phone: a code from the current authenticator or a recovery code, always asked for.
  def verify
    return redirect_to(setup_second_factor_path) unless @factor

    result = with_factor_locked do
      check_second_factor("replace_second_factor", words: "move to a new phone", button: "Continue", back: account_path).tap do |checked|
        SecondFactors.approve_replacement!(Current.operator_session) if checked.passed?
      end
    end
    return second_factor_refused unless result.passed?

    flash[:notice] = "Recovery code used. You have #{result.codes_left} left." if result.recovery
    redirect_to setup_second_factor_path
  end

  # Ask again now (owner, 2026-12-22): the code this session gave stops counting.
  def ask_again
    SecondFactors.ask_again!(Current.operator_session)
    redirect_to account_path, notice: "The next action that needs a code asks for one."
  end

  def enrol
    status, @codes = SecondFactors.complete_enrolment!(Current.operator_session, params[SecondFactorRequired::PARAM])
    case status
    when :wrong
      @step = :scan
      @secret = Current.operator_session.pending_second_factor_secret
      @wrong_code = true
      render :setup, status: :unprocessable_content
    when :expired
      redirect_to setup_second_factor_path, alert: "That setup page ran out (10 minutes after the Google sign-in). Nothing was set up. Start again."
    when :locked
      @step = :replace
      render :setup, status: :too_many_requests
    else
      @replaced = status == :replaced
      render :recovery_codes
    end
  end

  def new_recovery_codes
    redirect_to account_path unless @factor
  end

  def create_recovery_codes
    return redirect_to(account_path) unless @factor

    result = nil
    @codes = with_factor_locked do
      result = check_second_factor("replace_recovery_codes", words: "make new recovery codes", button: "Make new codes", back: account_path)
      SecondFactors.replace_recovery_codes!(current_operator) if result.passed?
    end
    return second_factor_refused unless @codes

    @new_codes = true
    render :recovery_codes
  end

  private

  # The code check alone; a refusal is rendered by the caller after the transaction, so no
  # page is drawn while the locks are held (R67-9).
  def check_second_factor(purpose, **asked)
    asks_second_factor(**asked)
    @second_factor_result = SecondFactors.step_up(operator_session: Current.operator_session, code: params[SecondFactorRequired::PARAM], purpose:)
  end

  # The code check and what it allows happen in one transaction that holds the operator and factor locks, taken in
  # the same order as setting up, replacing, and resetting: a replacement or reset in another
  # session cannot land between them, so a code checked against the old factor never approves anything for a new one.
  def with_factor_locked(&)
    Operator.transaction do
      current_operator.lock!
      SecondFactor.lock.find_by(operator: current_operator)
      yield
    end
  end

  def load_factor
    @factor = SecondFactor.find_by(operator: current_operator)
  end
end
