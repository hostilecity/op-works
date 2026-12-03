# A signed-in dashboard session (FR-S.3, ADR 0006). The browser holds a random token in the encrypted session
# cookie; only its SHA-256 digest is stored. A session is valid until it is revoked (sign-out), goes idle,
# reaches its absolute lifetime, or its operator leaves the allowlist.
#
# The second factor's per-session state lives here too: when this session last signed in with Google
# (google_authenticated_at), when it last passed the step-up check (second_factor_passed_at, the start of its
# fixed 5-minute window), a key shown for setting up an authenticator that has not been checked yet, and when moving
# to a new phone was approved with a code.
class OperatorSession < ApplicationRecord
  # last_seen_at is written at most this often, so idle timeouts are accurate to about a minute.
  LAST_SEEN_RESOLUTION = 1.minute

  belongs_to :operator

  encrypts :pending_second_factor_secret, key_provider: SecondFactorKeyProvider.instance

  def self.digest(token) = OpenSSL::Digest::SHA256.hexdigest(token)

  # Returns [session, plaintext_token]. Also clears this operator's sessions that can no longer be used.
  def self.start!(operator, now: Time.current)
    where(operator:).where("revoked_at IS NOT NULL OR created_at < ?", now - absolute_timeout).delete_all
    token = SecureRandom.urlsafe_base64(32)
    [ create!(operator:, token_digest: digest(token), last_seen_at: now, google_authenticated_at: now), token ]
  end

  # The live session for a token, or nil.
  def self.authenticate(token, now: Time.current)
    return nil if token.blank?

    authenticate_session(includes(:operator).find_by(token_digest: digest(token.to_s)), now:)
  end

  # The session, re-read, if it is still live and its operator still allowlisted; otherwise nil.
  def self.authenticate_session(session, now: Time.current)
    session = find_by(id: session&.id)
    session if session&.live?(now) && session.operator.allowlisted?
  end

  # Closes the live-update connections of these sessions (sign-out, removal from the allowlist), once the change that
  # ended them has committed.
  def self.disconnect(sessions)
    ids = sessions.map(&:id)
    ActiveRecord.after_all_transactions_commit do
      where(id: ids).find_each { ActionCable.server.remote_connections.where(operator_session: _1).disconnect(reconnect: false) }
    end
  end

  def self.idle_timeout = Rails.configuration.x.sessions.idle_timeout

  def self.absolute_timeout = Rails.configuration.x.sessions.absolute_timeout

  def live?(now = Time.current)
    revoked_at.nil? && now - created_at <= self.class.absolute_timeout && now - last_seen_at <= self.class.idle_timeout
  end

  def record_activity!(now = Time.current)
    update_column(:last_seen_at, now) if last_seen_at < now - LAST_SEEN_RESOLUTION
  end

  def revoke!(now = Time.current)
    return unless revoked_at.nil?

    update!(revoked_at: now)
    self.class.disconnect([ self ])
  end
end
