# The operator's second factor (FR-S.2, FR-S.3, ADR 0006, P1-ACCESS): a TOTP authenticator, its recovery codes, and
# the step-up check every approval requires. Ported from fleet-cmdb (its P3-S09) with its numbers, the constants below
# (mockups: docs/mockups/console/account.html, Q6).
#
# Everything here runs on the server. Controllers reach it through SecondFactorRequired (the step-up check) and
# SecondFactorsController (setting up); the console reset is bin/rails second_factor:reset.
module SecondFactors
  SESSION = 8.hours # one accepted code lasts for the working session: fixed, from the last one, per session; using it does not extend it
  REPLACEMENT_WINDOW = 5.minutes # an approved move to a new phone is finished within this
  FRESH_SIGN_IN_WINDOW = 10.minutes # a new Google round trip this recent before a key is shown
  MAX_FAILURES = 5 # wrong codes per operator ...
  FAILURE_PERIOD = 15.minutes # ... within this time ...
  LOCK_PERIOD = 15.minutes # ... lock the step-up this long
  METHOD = "authenticator app (TOTP)".freeze

  # Why a code was asked for. Each approval (FR-S.2) adds its purpose here; P1-AUDIT records it.
  PURPOSES = {
    "approve" => "approving a run",
    "replace_second_factor" => "moving to a new phone",
    "replace_recovery_codes" => "making new recovery codes",
    "change_integration" => "changing an integration",
    "change_host_capacity" => "changing the host's capacity",
    "promote_image" => "promoting an image",
    "change_service_secret" => "changing a service secret",
    "resume_move" => "resuming a move",
    "abandon_move" => "abandoning a move's import",
    "upgrade_postgres" => "upgrading PostgreSQL",
    "replace_database" => "replacing a database",
    "remove_access_protection" => "removing Cloudflare Access protection",
    "delete_volume" => "deleting a volume",
    "skip_rebuild_backup" => "rebuilding an instance without its backup",
    "reboot_instance" => "rebooting an instance",
    "stop_instance" => "stopping an instance",
    "start_instance" => "starting an instance",
    "change_maintenance" => "turning maintenance on or off",
    "add_ssh_key" => "adding an SSH key to instances",
    "remove_ssh_key" => "removing an SSH key from instances",
    "show_container_logs" => "showing a container's logs"
  }.freeze

  # Whether an accepted code covers a purpose for the working session, or it needs a new code every time (CODE-DIALOG,
  # FR-S.2; owner, 2026-12-22). Every purpose is on one of the two: one on neither stops the app here, as it loads.
  ALWAYS_ASKED = %w[delete_volume replace_database remove_access_protection change_integration replace_second_factor replace_recovery_codes remove_ssh_key].freeze
  ONCE_A_SESSION = %w[approve resume_move abandon_move change_service_secret upgrade_postgres promote_image change_host_capacity skip_rebuild_backup reboot_instance stop_instance start_instance change_maintenance show_container_logs add_ssh_key].freeze

  # The purposes that aren't on exactly one list.
  def self.unlisted(purposes) = purposes.reject { ALWAYS_ASKED.include?(_1) ^ ONCE_A_SESSION.include?(_1) }

  # Raises for a purpose that isn't on exactly one list.
  def self.check_lists!(purposes = PURPOSES.keys)
    raise ArgumentError, "list each second factor purpose once, in ALWAYS_ASKED or ONCE_A_SESSION: #{unlisted(purposes).to_sentence}" if unlisted(purposes).any?
  end
  check_lists!

  class NotEnrolled < StandardError; end

  # A session's accepted code, pending key, and replacement approval, as a replacement or reset leaves them.
  CLEARED_SESSION_STATE = { second_factor_valid_until: nil, pending_second_factor_secret: nil, second_factor_replacement_approved_at: nil }.freeze

  # The outcome of a step-up check. status is one of:
  #   :passed         an earlier code still counts, or this one was accepted (recovery: true if it was a recovery code)
  #   :not_enrolled   the operator has no second factor
  #   :code_required  no code was given and one is needed
  #   :wrong          the code matched nothing
  #   :reused         a 6-digit code for a step that was already accepted (a code works once)
  #   :locked         too many wrong codes; nothing is accepted until locked_until
  Result = Struct.new(:status, :purpose, :valid_until, :attempts_left, :locked_until, :recovery, :codes_left, keyword_init: true) do
    def passed? = status == :passed

    def refused_code? = status.in?(%i[wrong reused locked])
  end

  module_function

  # Until when this session needs no code (but for ALWAYS_ASKED), or nil.
  def valid_until(operator_session, now: Time.current) = operator_session&.second_factor_valid_until&.then { _1 if _1 > now }

  # Ask again now, on Your account: the next action needs a code, in this session.
  def ask_again!(operator_session) = operator_session.update!(second_factor_valid_until: nil)

  def fresh_sign_in?(operator_session, now: Time.current)
    signed_in_at = operator_session&.google_authenticated_at
    signed_in_at.present? && signed_in_at > now - FRESH_SIGN_IN_WINDOW
  end

  # Moving to a new phone needs its own code (purpose replace_second_factor, always asked for), not one
  # accepted earlier: approve_replacement! records it after that check passes, and starting the replacement needs it within
  # REPLACEMENT_WINDOW.
  def approve_replacement!(operator_session, now: Time.current)
    operator_session.update!(second_factor_replacement_approved_at: now)
  end

  def replacement_approved?(operator_session, now: Time.current)
    approved_at = operator_session&.second_factor_replacement_approved_at
    approved_at.present? && approved_at > now - REPLACEMENT_WINDOW
  end

  # The step-up check (see SecondFactorRequired). The purpose alone says whether a code accepted earlier will do.
  def step_up(operator_session:, code:, purpose:, now: Time.current) = StepUp.new(operator_session:, code:, purpose:, now:).call

  # Starts setting up (or moving to a new phone): a new key for this session only, shown once by the caller and
  # usable until FRESH_SIGN_IN_WINDOW after the Google sign-in. Showing the page again makes a new key. Returns nil
  # if the session may not set up now: it needs a fresh Google sign-in and, to replace an existing factor, an
  # approved replacement and no lock.
  def begin_enrolment!(operator_session, now: Time.current)
    return nil unless fresh_sign_in?(operator_session, now:)

    factor = SecondFactor.find_by(operator_id: operator_session.operator_id)
    return nil if factor && (factor.locked?(now) || !replacement_approved?(operator_session, now:))

    secret = Totp.generate_secret
    operator_session.update!(pending_second_factor_secret: secret)
    secret
  end

  # Checks the first code from the new authenticator against this session's pending key. On a match the factor is
  # on (or replaced) before the recovery codes are shown. Returns [status, codes]: :enrolled or :replaced with the
  # 10 new plaintext codes, or with nil :wrong (the key stays pending), :expired (start again), or :locked (a
  # replacement while the step-up is locked).
  #
  # Everything is read and decided under locks taken in one order, operator, then factor, then session, as the
  # step-up check and the reset do: two submits of one key cannot both succeed, and a lock or a reset that lands
  # after the page was shown is seen here.
  def complete_enrolment!(operator_session, code, now: Time.current)
    operator = operator_session.operator
    Operator.transaction do
      operator.lock!
      factor = SecondFactor.lock.find_by(operator:)
      operator_session.lock!
      secret = operator_session.pending_second_factor_secret
      next [ :expired, nil ] unless secret.present? && fresh_sign_in?(operator_session, now:)
      next [ :locked, nil ] if factor&.locked?(now)
      next [ :expired, nil ] if factor && !replacement_approved?(operator_session, now:)

      step = Totp.matching_step(secret, code.to_s.gsub(/\s/, "").first(16), now:)
      next [ :wrong, nil ] unless step

      factor ||= SecondFactor.new(operator:)
      replacing = factor.persisted?
      factor.update!(secret:, last_used_step: step, enrolled_at: now, last_accepted_at: now, failed_attempts: 0, failures_started_at: nil)
      codes = RecoveryCodes.issue!(factor, now:)
      Audit.record(actor: operator, action: replacing ? Audit::Actions::SECOND_FACTOR_REPLACED : Audit::Actions::SECOND_FACTOR_ENROLLED,
                   target: operator, changes: { "method" => METHOD, "codes_issued" => codes.size })
      # Codes accepted from the old authenticator stop counting, in every session; the code just checked counts in this one.
      operator.operator_sessions.where.not(id: operator_session.id).update_all(CLEARED_SESSION_STATE)
      operator_session.update!(**CLEARED_SESSION_STATE, second_factor_valid_until: now + SESSION)
      [ replacing ? :replaced : :enrolled, codes ]
    end
  end

  # New recovery codes in place of the old ones, after a passed step-up with a fresh code. Returns the plaintext codes.
  def replace_recovery_codes!(operator, now: Time.current)
    Operator.transaction do
      factor = SecondFactor.lock.find_by!(operator:)
      RecoveryCodes.issue!(factor, now:).tap do |codes|
        Audit.record(actor: operator, action: Audit::Actions::SECOND_FACTOR_RECOVERY_CODES_REPLACED, target: operator, changes: { "codes_issued" => codes.size })
      end
    end
  end

  # The lost-authenticator recovery (ADR 0006): from the server console only, never the web. Removes the operator's
  # authenticator and recovery codes, and ends every accepted code and pending setup, and records it with the system as
  # the actor. Returns the operator.
  #
  # Operators are keyed by Google account, so one email can have two (a Google account deleted and made again). The
  # reset is for the one that signed in last: that is who is locked out (R67-6).
  def reset!(email)
    operator = Operator.latest_for_email(email) or raise NotEnrolled, "no operator has signed in as #{email}"

    Operator.transaction do
      operator.lock!
      factor = SecondFactor.lock.find_by(operator:) or raise NotEnrolled, "#{operator.email} has no second factor"
      factor.destroy!
      operator.operator_sessions.update_all(CLEARED_SESSION_STATE)
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::SECOND_FACTOR_RESET, target: operator,
                   changes: { "second_factor" => [ METHOD, nil ], "source" => "bin/rails second_factor:reset on the console instance" })
    end
    operator
  end
end
