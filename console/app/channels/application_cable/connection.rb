module ApplicationCable
  # Live updates (run logs and states, P1-RUNS) for signed-in operators only. The connection reads the same server-side
  # session as every page: the session cookie's token must name a live session of an operator still on the allowlist,
  # or the connection is refused. Streams are named by signed Turbo stream names, so a page can only follow what it was
  # rendered with.
  class Connection < ActionCable::Connection::Base
    identified_by :current_operator

    def connect
      self.current_operator = find_operator or reject_unauthorized_connection
    end

    private

    def find_operator
      session = cookies.encrypted[Rails.application.config.session_options.fetch(:key)]
      token = session.is_a?(Hash) && session["operator_session_token"]
      token.is_a?(String) && OperatorSession.authenticate(token)&.operator
    end
  end
end
