module Generated
  # A tenant's deploy key in git (SSH-KEYS, ADR 0013): tf-config/generated/ssh_keys/<tenant>.tfvars, its public half alone. No
  # root declares the variable, and Terraform is never given the file: the console's worker (Runs::ConsoleKey) and
  # tf-config/bin/tf read it and add the key to admin_ssh_public_keys for that tenant's root.
  class DeployKeyFile
    FOLDER = "tf-config/generated/ssh_keys".freeze
    PATH = %r{\A#{FOLDER}/(?<tenant>[a-z][a-z0-9-]{0,23})\.tfvars\z}
    VARIABLE = "deploy_ssh_public_keys".freeze
    LINE = %r{^#{VARIABLE} = \["(?<key>[a-z0-9-]+ [A-Za-z0-9+/]+=*) (?<comment>[a-z0-9-]+)"\]$}

    def self.path_for(tenant) = "#{FOLDER}/#{tenant}.tfvars"

    # The key ("type body") in main's file, or nil without one. One the console didn't write is refused: nobody knows whose it is.
    def self.read(repo, tenant)
      path = Pathname(repo).join(path_for(tenant))
      return nil unless path.exist? || path.symlink?

      text = path.read if path.file? && !path.symlink?
      match = LINE.match(text) if Header.state(text) == :intact
      raise Refused.new(:edited, path_for(tenant), "#{path_for(tenant)} isn't as the console wrote it, so #{tenant}'s deploy key can't be read. Put it back as it was in a pull request.") unless match

      match[:key]
    end

    attr_reader :tenant, :public_key

    # public_key: "type body", without a comment.
    def initialize(tenant:, public_key:)
      raise ArgumentError, "#{tenant.to_s.first(64).inspect} isn't a new tenant's name" unless Tenants::Roots::NAME.match?(tenant.to_s)
      raise ArgumentError, "a deploy key is a public key, without its comment" unless SshKey.read(public_key) == public_key

      @tenant = tenant
      @public_key = public_key
    rescue SshKey::Refused => e
      raise ArgumentError, e.message
    end

    def path = self.class.path_for(tenant)

    def name = tenant

    def declarations = []

    def content = Header.wrap(body)

    def body
      <<~HCL
        # Tenant #{tenant}'s deploy key (SSH-KEYS, ADR 0013): the public half. The console's worker and tf-config/bin/tf put it on the
        # tenant's new and rebuilt instances, beside admin_ssh_public_keys. No root declares this variable.
        #{VARIABLE} = ["#{public_key} #{tenant}-deploy-key"]
      HCL
    end
  end
end
