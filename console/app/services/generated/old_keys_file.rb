module Generated
  # The deploy keys that were taken off an instance (DEPLOY-KEY-INSTANCE, ADR 0013): instance_<name>.deploy.old beside its key's file, a
  # fingerprint and a date on each line. They come off that instance alone, whenever it is back, and also for a console whose database
  # is older than that. Its own file is one instance's, so two changes never write the same one, and it goes where the instance goes.
  class OldKeysFile
    PATH = %r{\A(?<root>tf-config/(?:projects|tenants)/[a-z][a-z0-9-]{0,23})/instance_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.deploy\.old\z}
    LINE = %r{\A(?<fingerprint>SHA256:[A-Za-z0-9+/]{43}) (?<on>\d{4}-\d\d-\d\d)\z}

    def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/instance_#{name}.deploy.old"

    # Main's: [{ "fingerprint", "on" }], none without a file. One that the console didn't write is refused.
    def self.read(repo, tenant, name)
      path = Pathname(repo).join(path_for(tenant, name))
      return [] unless path.exist? || path.symlink?

      text = path.read if path.file? && !path.symlink?
      raise Refused.new(:edited, path_for(tenant, name), "#{path_for(tenant, name)} isn't as the console wrote it. Put it back as it was in a pull request.") unless Header.state(text) == :intact

      text.lines(chomp: true).filter_map { LINE.match(_1)&.named_captures }
    end

    attr_reader :tenant, :name, :keys

    def initialize(tenant:, name:, keys:)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless InstanceFile::NAME.match?(name.to_s)
      raise ArgumentError, "not a key's fingerprint and a date" unless keys.all? { LINE.match?(_1.values_at("fingerprint", "on").join(" ")) }

      @tenant, @name, @keys = tenant, name, keys
    end

    def path = self.class.path_for(tenant, name)

    def declarations = []

    def content = Header.wrap("# Deploy keys that were taken off this instance (DEPLOY-KEY-INSTANCE, ADR 0013).\n#{keys.map { "#{_1['fingerprint']} #{_1['on']}\n" }.join}")
  end
end
