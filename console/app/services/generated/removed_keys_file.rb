module Generated
  # The keys that were removed (SSH-KEYS, ADR 0013): tf-config/generated/ssh_keys_removed.yml, each with whose it was and when. Only
  # fingerprints. main's lists of keys come first: one that was added again since is there too, and counts. It is for a console
  # whose database is older than a removal: it knows the key when it reads it on an instance (Runs::SshKeysReadJob).
  class RemovedKeysFile
    PATH = "tf-config/generated/ssh_keys_removed.yml".freeze
    FINGERPRINT = %r{\ASHA256:[A-Za-z0-9+/]{43}\z}

    # The entries in main's file, or none without one. One the console didn't write is refused.
    def self.read(repo)
      path = Pathname(repo).join(PATH)
      return [] unless path.exist? || path.symlink?

      text = path.read if path.file? && !path.symlink?
      raise Refused.new(:edited, PATH, "#{PATH} isn't as the console wrote it. Put it back as it was in a pull request.") unless Header.state(text) == :intact

      YAML.safe_load(text).fetch("removed")
    end

    attr_reader :keys

    # keys: [{ "fingerprint", "name", "tenant" (nil for a key on every instance), "on" (YYYY-MM-DD) }].
    def initialize(keys:)
      keys.each do |key|
        raise ArgumentError, "not a key's fingerprint" unless FINGERPRINT.match?(key["fingerprint"].to_s)
        raise ArgumentError, "not a new tenant's name" unless key["tenant"].nil? || Tenants::Roots::NAME.match?(key["tenant"])
        raise ArgumentError, "not a date" unless key["on"].to_s.match?(/\A\d{4}-\d\d-\d\d\z/)
      end
      @keys = keys
    end

    def path = PATH

    def name = "ssh_keys_removed"

    def declarations = []

    def content = Header.wrap(body)

    def body
      entries = keys.map { |key| "  - fingerprint: #{key['fingerprint'].to_json}\n    name: #{key['name'].to_s.to_json}\n    tenant: #{key['tenant'].to_json}\n    \"on\": #{key['on'].to_json}\n" }
      "# SSH keys that were removed (SSH-KEYS, ADR 0013). They come off every instance. One that is in a list of keys too was added\n# again, and counts.\nremoved:\n#{entries.join}"
    end
  end
end
