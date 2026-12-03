# The Active Record encryption key for second-factor secrets only (R67-1, ADR 0003, ADR 0006). The app sets no global
# encryption key: a plain `encrypts` elsewhere (provider credentials, P1-INTEGRATIONS) must bring its own, worker-only
# key, and can never fall back to this web-only one.
#
# The key comes from SECOND_FACTOR_KEY (config/initializers/encryption.rb) and is derived on first use, so the worker,
# which holds no such key, still loads these models.
class SecondFactorKeyProvider
  def self.instance = @instance ||= new

  def encryption_key = provider.encryption_key

  def decryption_keys(message) = provider.decryption_keys(message)

  private

  def provider
    @provider ||= begin
      key = Rails.configuration.x.second_factor.encryption_key or raise ActiveRecord::Encryption::Errors::Configuration, "SECOND_FACTOR_KEY is not set"
      ActiveRecord::Encryption::DerivedSecretKeyProvider.new(key)
    end
  end
end
