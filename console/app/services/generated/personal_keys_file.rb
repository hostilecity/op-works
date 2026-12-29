module Generated
  # The keys that open every instance (SSH-KEYS, ADR 0013): tf-config/generated/ssh_keys.tfvars, admin_ssh_public_keys, with the
  # console's own. The worker and tf-config/bin/tf pass it to Terraform after shared.tfvars, for every root.
  class PersonalKeysFile
    PATH = "tf-config/generated/ssh_keys.tfvars".freeze
    NAME = /\A[A-Za-z0-9][A-Za-z0-9 ._@-]{0,62}\z/
    LINE = %r{\A[a-z0-9@.-]+ [A-Za-z0-9+/]+=* [A-Za-z0-9][A-Za-z0-9 ._@-]{0,62}\z}

    # The lines ("type body name") in main's file. One the console didn't write is refused, and so is none at all: a list is never made
    # up here, since whoever is left off can't sign in.
    def self.read(repo)
      path = Pathname(repo).join(PATH)
      text = path.read if path.file? && !path.symlink?
      raise Refused.new(:edited, PATH, "#{PATH} isn't as the console wrote it, so its keys can't be changed here. Put it back as it was in a pull request.") unless Header.state(text) == :intact

      Runs::ConsoleKey.listed([ path ])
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

    def body
      "# Who may sign in to every instance over SSH (SSH-KEYS, ADR 0013): the owner's keys and the console's own. A new instance's first\n" \
        "# boot has them; the console puts them on the others. Change them in Settings, SSH keys.\n#{Runs::ConsoleKey::VARIABLE} = [\n#{lines.map { "  #{_1.to_json},\n" }.join}]\n"
    end
  end
end
