module ApplicationCable
  # Live updates (run logs and states, P1-RUNS) for signed-in operators only. The connection reads the same server-side
  # session as every page: the session cookie's token must name a live session of an operator still on the allowlist,
  # or the connection is refused. Streams are named by signed Turbo stream names, so a page can only follow what it was
  # rendered with.
  #
  # An open connection doesn't outlive its session (review R71-7). It is identified by the session, so signing out and
  # removing the operator from the allowlist close it at once (OperatorSession.disconnect), and every stream re-checks
  # the session each minute (SessionCheck), which catches idle and absolute timeouts.
  class Connection < ActionCable::Connection::Base
    identified_by :operator_session

    def connect
      self.operator_session = find_session or reject_unauthorized_connection
    end

    def current_operator = operator_session.operator

    # The session as it stands now: still live, and its operator still allowlisted.
    def session_live? = OperatorSession.authenticate_session(operator_session).present?

    private

    def find_session
      session = cookies.encrypted[Rails.application.config.session_options.fetch(:key)]
      token = session.is_a?(Hash) && session["operator_session_token"]
      OperatorSession.authenticate(token) if token.is_a?(String)
    end
  end
end
