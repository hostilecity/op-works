# The operator session cookie (P1-ACCESS): secure in production, HTTP-only, SameSite=Lax (the OAuth callback is a
# top-level redirect from Google). It holds only a random token; sessions live server-side (OperatorSession), and
# ApplicationController enforces the idle and absolute timeouts, as in Fleet Security.
Rails.application.config.session_store :cookie_store,
  key: "_homelab_console_session", secure: Rails.env.production?, httponly: true, same_site: :lax

Rails.application.configure do
  config.x.sessions.idle_timeout = Integer(ENV.fetch("SESSION_IDLE_MINUTES", "120")).minutes
  config.x.sessions.absolute_timeout = Integer(ENV.fetch("SESSION_ABSOLUTE_HOURS", "12")).hours
end
