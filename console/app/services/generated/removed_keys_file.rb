module Generated
  # The keys that were on every instance and were taken off (SSH-KEYS, ADR 0013): tf-config/generated/ssh_keys_removed.yml, each with its
  # name and when. Only fingerprints. An instance that is back late loses them from this, also when the console's database is older than
  # a removal. main's list of keys comes first: one that was added again is taken off this one.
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

    # keys: [{ "fingerprint", "name", "on" (YYYY-MM-DD) }].
    def initialize(keys:)
      keys.each do |key|
        raise ArgumentError, "not a key's fingerprint" unless FINGERPRINT.match?(key["fingerprint"].to_s)
        raise ArgumentError, "not a date" unless key["on"].to_s.match?(/\A\d{4}-\d\d-\d\d\z/)
      end
      @keys = keys
    end

    def path = PATH

    def name = "ssh_keys_removed"

    # Values, not a declaration.
    def declarations = []

    def content = Header.wrap(body)

    def body
      entries = keys.map { |key| "  - fingerprint: #{key['fingerprint'].to_json}\n    name: #{key['name'].to_s.to_json}\n    \"on\": #{key['on'].to_json}\n" }
      "# SSH keys that were on every instance and were removed (SSH-KEYS, ADR 0013). They come off every instance.\nremoved:#{entries.any? ? "\n#{entries.join}" : " []\n"}"
    end
  end
end
