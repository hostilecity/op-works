module Generated
  # The keys that open every instance (SSH-KEYS, ADR 0013): tf-config/generated/ssh_keys.tfvars, admin_ssh_public_keys, with the
  # console's own. The worker and tf-config/bin/tf pass it to Terraform after shared.tfvars, for every root.
  class PersonalKeysFile
    PATH = "tf-config/generated/ssh_keys.tfvars".freeze
    NAME = /\A[A-Za-z0-9][A-Za-z0-9 ._@-]{0,62}\z/
    LINE = %r{\A[a-z0-9@.-]+ [A-Za-z0-9+/]+=* [A-Za-z0-9][A-Za-z0-9 ._@-]{0,62}\z}

    SHARED = "tf-config/shared.tfvars".freeze

    # The lines ("type body name") in main's file. One the console didn't write is refused, and so is none at all, or an empty one: a
    # list is never made up here, since whoever is left off can't sign in.
    def self.read(repo)
      path = Pathname(repo).join(PATH)
      text = path.read if path.file? && !path.symlink?
      lines = listed(path) if Header.state(text) == :intact
      return lines if lines.present? && lines.all? { LINE.match?(_1) } && Header.wraps?(text, body_of(lines))

      raise Refused.new(:edited, PATH, "#{PATH} #{text ? "isn't as the console wrote it" : 'is missing'}, so nobody knows which keys belong on the instances. Put it back as it was in a pull request.")
    end

    # Before anything is planned with a checkout: its list is there and the console's own, and shared.tfvars, which had the list and
    # keeps it for the release before this one, says the same. A commit from before the file has it in shared.tfvars alone.
    def self.check!(repo)
      shared = shared_lines(repo)
      return if shared.present? && !Pathname(repo).join(PATH).then { _1.exist? || _1.symlink? }

      return if read(repo) == shared || shared.nil?

      raise Refused.new(:edited, SHARED, "#{SHARED} and #{PATH} list different SSH keys. Make them the same in a pull request.")
    end

    # A list with anything but plain keys isn't the console's.
    def self.listed(path)
      Runs::ConsoleKey.listed([ path ])
    rescue Runs::Failure
      nil
    end
    private_class_method :listed

    # The list in shared.tfvars, or nil once it is gone from there.
    def self.shared_lines(repo)
      path = Pathname(repo).join(SHARED)
      Runs::ConsoleKey.listed([ path ]) if path.file? && Runs::ConsoleKey.sets?(path)
    end

    def self.body_of(lines)
      "# Who may sign in to every instance over SSH (SSH-KEYS, ADR 0013): the owner's keys and the console's own. A new instance's first\n" \
        "# boot has them; the console puts them on the others. Change them in Settings, SSH keys.\n#{Runs::ConsoleKey::VARIABLE} = [\n#{lines.map { "  #{_1.to_json},\n" }.join}]\n"
    end

    attr_reader :lines

    def initialize(lines:)
      raise ArgumentError, "a list of keys is never empty" if lines.blank?
      raise ArgumentError, "not a public key with a plain name" unless lines.all? { LINE.match?(_1) }
      raise ArgumentError, "a key is on the list twice" if lines.map { _1.split(" ").first(2) }.uniq.size < lines.size

      @lines = lines
    end

    def path = PATH

    def name = "ssh_keys"

    # A variable's value, not a declaration.
    def declarations = []

    def content = Header.wrap(body)

    def body = self.class.body_of(lines)
  end
end
