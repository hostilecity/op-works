module Generated
  # An instance's deploy key in git (DEPLOY-KEY-INSTANCE, ADR 0013): instance_<name>.deploy.pub beside the instance's own file, its public
  # half alone, on one line. The instance's file reads it for first boot, if it is there. It has no checksum: whether the key on main
  # is the one that was approved is told by its fingerprint (Instance#deploy_key).
  #
  # The line goes into first boot's data as it is, so nothing but one plain key may be in the file: no options, no second line, and no
  # comment that is more than a name. Else it could add what the approval doesn't name, or leave an instance nobody can sign in to. No plan
  # that makes an instance goes on with another file (Runs::ChangeRequestWork#refuse_key_files!, and tf-config/bin/tf).
  class InstanceKeyFile
    PATH = %r{\A(?<root>tf-config/(?:projects|tenants)/[a-z][a-z0-9-]{0,23})/instance_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.deploy\.pub\z}

    def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/#{InstanceFile.key_file(name)}"

    # The key ("type body") in main's file, or nil without one. Refused when it isn't one plain public key.
    def self.read(repo, tenant, name)
      path = Pathname(repo).join(path_for(tenant, name))
      return nil unless path.exist? || path.symlink?

      key(path.file? && !path.symlink? ? path.read : nil) or
        raise Refused.new(:edited, path_for(tenant, name), "#{path_for(tenant, name)} isn't one public key, so #{name}'s deploy key can't be read. Put it back as it was in a pull request.")
    end

    # As tf-config/bin/tf checks it too.
    LINE = %r{\A(?<key>[a-z0-9@.-]+ [A-Za-z0-9+/]+=*)(?: [A-Za-z0-9._@-]+)?\n?\z}

    # "type body" of a file's text, or nil.
    def self.key(text)
      SshKey.read(LINE.match(text)[:key]) if text&.match?(LINE)
    rescue SshKey::Refused
      nil
    end

    attr_reader :tenant, :name, :public_key, :replaces

    # public_key: "type body", without a comment. replaces: the fingerprint of the key whose place it takes, or nil.
    def initialize(tenant:, name:, public_key:, replaces: nil)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless InstanceFile::NAME.match?(name.to_s)
      raise ArgumentError, "a deploy key is a public key, without its comment" unless SshKey.read(public_key) == public_key

      @tenant, @name, @public_key, @replaces = tenant, name, public_key, replaces
    rescue SshKey::Refused => e
      raise ArgumentError, e.message
    end

    def path = self.class.path_for(tenant, name)

    def declarations = []

    def content = "#{public_key} #{name}-deploy-key\n"
  end
end
