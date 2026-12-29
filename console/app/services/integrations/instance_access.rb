module Integrations
  # The console's way into its instances (Settings, Instance access): whether an instance made now could be signed in to,
  # and which were made with an earlier key. The web app can't open the key, so it reads what its last test recorded.
  module InstanceAccess
    PUBLIC_KEY = /\b((?:ssh|ecdsa)-[a-z0-9-]+ AAAA[A-Za-z0-9+\/]+=*)/

    class << self
      # Why no instance can be made or rebuilt now, or nil: the console couldn't sign in to it. One not tested yet is let
      # through: the worker opens the key before it plans.
      def refusal(integration = Integration.for("vm_access"))
        return "Instance access isn't set up, so the console couldn't sign in to the instance" unless integration.set_up?

        "Instance access failed its last test, so the console couldn't sign in to the instance" if integration.status == :failed
      end

      # An OpenSSH public key's fingerprint, as ssh-keygen -l says it.
      def fingerprint(public_key) = "SHA256:#{Digest::SHA256.base64digest(public_key.split(' ')[1].unpack1('m')).delete('=')}"

      # The saved key's fingerprint, or nil until a test of it passed.
      def current(integration = Integration.for("vm_access")) = public_key(integration)&.then { fingerprint(_1) }

      # Its public half, "type body", or nil until then.
      def public_key(integration = Integration.for("vm_access"))
        return nil unless integration.set_up? && %i[passed expiring].include?(integration.last_result)

        integration.check_results.filter_map { _1["text"].to_s[PUBLIC_KEY, 1] if _1["ok"] }.first
      end

      # The instances whose last known key isn't the saved one: the one they were made or rebuilt with, or signed in to with
      # since (Runs::SizeCheckJob). One the console never signed in to since it records this isn't here: nobody knows.
      def with_earlier_key
        key = current or return Instance.none
        Instance.current.where.not(console_key: [ nil, key ]).order(:name)
      end
    end
  end
end
