# Encryption at rest for operator second-factor keys (P1-ACCESS, ADR 0006), as in Fleet Security. Active Record encryption
# with a key from SECOND_FACTOR_KEY, used only by the second-factor attributes (SecondFactorKeyProvider), so a database dump or backup alone does not reveal any TOTP key, and recovery
# codes are stored as HMACs keyed from it, so a dump cannot be brute forced offline either.
#
# It is its own key: not SECRET_KEY_BASE (changing that signs everyone out but must not destroy every second factor),
# and not the integrations' decryption key, which only the worker holds (ADR 0003). The web role needs this one to
# check codes, so it is a web secret in config/deploy.yml. Losing or changing it makes every stored TOTP key and
# recovery code unusable; each operator is then reset with bin/rails second_factor:reset and sets up again.
Rails.application.configure do
  key = ENV["SECOND_FACTOR_KEY"].presence
  key ||= "EXAMPLE-development-and-test-encryption-key-not-secret" unless Rails.env.production?

  # No global primary key (R67-1): only SecondFactorKeyProvider uses this key, so a new `encrypts` elsewhere cannot fall
  # back to it and fails until it is given its own key.
  config.x.second_factor.encryption_key = key
  # The salt only stretches the key above; it need not be secret, and the key is already random.
  config.active_record.encryption.key_derivation_salt = "homelab-cloud console active record encryption"
  # No deterministic encryption is used: nothing is looked up by an encrypted value.
  config.active_record.encryption.support_unencrypted_data = false

  config.x.second_factor.recovery_code_key = key && ActiveSupport::KeyGenerator.new(key, iterations: 1_000).generate_key("homelab-cloud recovery codes", 32)

  config.after_initialize do
    next if ENV["SECRET_KEY_BASE_DUMMY"] # the Docker build precompiles assets without runtime settings
    next unless Rails.env.production?
    next if ENV["CONSOLE_ROLE"] == "worker" # it checks no codes, so it has no key (config/deploy.yml)

    raise "Set SECOND_FACTOR_KEY (at least 32 characters, for example `openssl rand -hex 32`)" if key.to_s.length < 32
  end
end
