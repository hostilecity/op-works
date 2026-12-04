# Keys for sealed provider credentials (P1-INTEGRATIONS, FR-S.5, ADR 0003; CredentialBox). Both roles have the public
# key, so the web app can seal a credential an operator saves. Only the worker has the private key, so only it can read
# one: the web container's configuration holds no provider credential and nothing that decrypts one (AC-1.3).
#
# Development and test use a fixed, public example pair; it protects nothing.
Rails.application.configure do
  # Public, so it protects nothing; production refuses it (CredentialBox.check_role!).
  config.x.credentials.example_public_key = "7Rtfl+fKAWDV/gKCx9DF8ONvwUkOhpMdA2pviREeSxg="
  example_private = "2ALuLepoIxdf3NfCuR6s7UGftHO2hu400aqR9971+FM="
  local = !Rails.env.production?

  config.x.credentials.public_key = ENV["CREDENTIALS_PUBLIC_KEY"].presence || (config.x.credentials.example_public_key if local)
  config.x.credentials.private_key = ENV["CREDENTIALS_PRIVATE_KEY"].presence || (example_private if local)

  config.after_initialize do
    CredentialBox.check_role!(ENV) if Rails.env.production? && !ENV["SECRET_KEY_BASE_DUMMY"]
  end
end
