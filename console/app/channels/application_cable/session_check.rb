module ApplicationCable
  # Closes a stream's connection once its session has ended, checked every minute. Turbo's StreamsChannel carries
  # every live update this app sends (config/initializers/action_cable.rb).
  module SessionCheck
    extend ActiveSupport::Concern

    CHECK_EVERY = 1.minute

    included do
      periodically :close_ended_session, every: CHECK_EVERY
    end

    private

    def close_ended_session
      connection.close(reason: ActionCable::INTERNAL[:disconnect_reasons][:unauthorized], reconnect: false) unless connection.session_live?
    end
  end
end
