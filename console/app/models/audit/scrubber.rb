module Audit
  # Keeps secret values out of audit changes (FR-S.4, NFR-1), as in fleet-cmdb. A key that looks like a secret raises
  # outside production, so the mistake is caught by tests, and is replaced with FILTERED in production, so a missed case
  # can never block an operator or leak the value. Name secrets in Audit.record's secrets: instead.
  module Scrubber
    # Case-insensitive and separator-agnostic: api_key, apiKey, api-key and APIKEY all match.
    SECRET_KEY = /token|secret|credential|digest|passw|authorization|bearer|api[_-]?key|private[_-]?key|access[_-]?key|otp|recovery_code\z|cookie|session_key/i
    FILTERED = "[FILTERED]".freeze

    module_function

    # mode: :raise or :filter.
    def call(value, mode:)
      case value
      when Hash
        value.to_h do |key, sub|
          if key.to_s.match?(SECRET_KEY)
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
