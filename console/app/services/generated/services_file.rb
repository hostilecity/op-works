module Generated
  # One instance's services and their inputs (P4-ROLES, FR-4.3, ADR 0009): <its tenant's root>/
  # instance_<name>.services.yml, beside its Terraform file, with the same generated header (FR-2.4). ansible/inventory.py
  # reads it; a secret input names an environment variable, never holds the value (ADR 0008).
  class ServicesFile
    # A services file as it was rendered when its change was made (review R152-2): its change keeps the bytes, so a
    # catalog recorded since can't make the open change invalid or change what is written.
    Rendered = Data.define(:tenant, :name, :content) do
      def path = ServicesFile.path_for(tenant, name)

      def declarations = []
    end
    PATH = %r{\A(?<root>tf-config/(?:projects|tenants)/[a-z][a-z0-9-]{0,23})/instance_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.services\.yml\z}

    attr_reader :tenant, :name, :services

    # tenant: its tenant's key; the file goes in that tenant's root.
    def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/instance_#{name}.services.yml"

    # The services in a committed file, or Invalid when the console didn't write it or it was edited since.
    def self.read(text, catalog:)
      raise ServiceCatalog::Invalid, "not a file the console generated, or edited since" unless Header.state(text) == :intact

      catalog.check_services(text.sub(/\A(?:#[^\n]*\n)+\n/, "").then { YAML.safe_load(_1) || {} })
    end

    # services: { role => { input => value } }, each role one Ansible installs, its dependencies on the same instance.
    def initialize(tenant:, name:, services:, catalog:)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless InstanceFile::NAME.match?(name.to_s)

      @tenant = tenant
      @name = name
      given = catalog.check_services(services.to_h { |service, inputs| [ service.to_s, inputs.to_h.deep_stringify_keys ] })
      @services = catalog.entries.keys.select { given.key?(_1) }.to_h do |service|
        [ service, catalog.fetch(service).inputs.keys.select { given[service].key?(_1) }.index_with { given[service][_1] } ]
      end
    end

    def path = self.class.path_for(tenant, name)

    # It declares no Terraform names, so Writer has nothing to check for clashes.
    def declarations = []

    def content = Header.wrap(body)

    # Services in catalog order, inputs in their entry's order, so the same services always render the same bytes.
    def body = YAML.dump(services).delete_prefix("---\n")
  end
end
