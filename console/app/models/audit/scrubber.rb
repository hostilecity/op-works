module Audit
  # Keeps secret values out of audit changes (FR-S.4, NFR-1), as in Fleet Security. A key that looks like a secret raises
  # outside production, so the mistake is caught by tests, and is replaced with FILTERED in production, so a missed case
  # can never block an operator or leak the value. Name secrets in Audit.record's secrets: instead.
  module Scrubber
    # A key is split into words (snake_case, kebab-case and camelCase alike) and refused when a word names a secret, so
    # recovery_codes, apiKey and client-secret are caught and image_digest or hotplug are not (review R70-2, R70-3).
    SECRET_WORDS = %w[
      token tokens secret secrets credential credentials password passwords passwd passphrase pin pins seed seeds
      key keys apikey privatekey code codes otp totp authorization bearer cookie cookies
    ].to_set.freeze
    # A count of something secret is not a secret: codes_issued, codes_left.
    COUNT_WORDS = %w[count issued left].to_set.freeze
    FILTERED = "[FILTERED]".freeze

    def self.secret_key?(key)
      words = key.to_s.gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase.split(/[^a-z0-9]+/).reject(&:empty?)
      words.any? { |word| SECRET_WORDS.include?(word) } && !COUNT_WORDS.include?(words.last)
    end

    module_function

    # mode: :raise or :filter.
    def call(value, mode:)
      case value
      when Hash
        value.to_h do |key, sub|
          if secret_key?(key)
            raise SecretInChangeset, "audit changes must not include #{key.inspect}; name it in secrets: instead" if mode == :raise

            [ key.to_s, FILTERED ]
          else
            [ key.to_s, call(sub, mode:) ]
          end
        end
      when Array then value.map { |sub| call(sub, mode:) }
      else value
      end
    end
  end
end
