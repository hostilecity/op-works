# Strict content security policy (NFR-1). Everything is served from this origin: no web fonts,
# CDNs or inline scripts. Importmap's script tags carry the per-request nonce.
Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self
    policy.base_uri    :self
    # Sign-in posts to /auth/google_oauth2, which redirects to Google, and browsers apply form-action to that redirect
    # too: with :self alone the button does nothing (seen on the first deploy, 2026-12-05). Only Google's sign-in host.
    policy.form_action :self, "https://accounts.google.com"
    policy.frame_ancestors :none
    policy.object_src  :none
    policy.font_src    :self
    policy.img_src     :self, :data
    policy.script_src  :self
    policy.style_src   :self
    policy.connect_src :self
  end

  config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
  config.content_security_policy_nonce_directives = %w[script-src style-src]
  config.content_security_policy_nonce_auto = true
end
