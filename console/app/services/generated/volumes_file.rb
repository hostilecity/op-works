module Generated
  # A retired instance's volumes (VOLUME-DISKS part 2, ADR 0017): volumes_<instance>.tf in the instance's own root, each
  # volume's vsphere_virtual_disk as its instance file declared it, with prevent_destroy, attached to nothing. A retire
  # writes it, with the volumes the file already holds; an Attach takes a volume out of it, and deletes it with its last.
  class VolumesFile
    FILE = /\Avolumes_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.tf\z/
    PATH = %r{\A(?<root>tf-config/(?:projects|tenants)/[a-z][a-z0-9-]{0,23})/volumes_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.tf\z}

    attr_reader :tenant, :name, :volumes

    # tenant: the root's key. name: the retired instance's. volumes: [{ "name", "size_gb", "path" }], at least one.
    def initialize(tenant:, name:, volumes:)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless InstanceFile::NAME.match?(name.to_s)

      @tenant = tenant
      @name = name
      @volumes = Array(volumes).map do |volume|
        raise ArgumentError, "a volume is a hash of name, size_gb and path" unless volume.is_a?(Hash)

        volume.stringify_keys.slice("name", "size_gb", "path").tap { InstanceFile.check_volume(_1.merge("unit" => 1)) }
      end.sort_by { _1["path"] }
      raise ArgumentError, "a volumes file holds at least one volume" if @volumes.empty?
      raise ArgumentError, "two volumes share a path" unless @volumes.map { _1["path"] }.uniq.size == @volumes.size
    end

    # The volumes a file in the console's form declares (this one, or an instance file): [{ "name", "size_gb", "path" }].
    DECLARED = /^resource "vsphere_virtual_disk" "[^"]+" \{\n\s+size\s+= (?<size>\d+)\n\s+vmdk_path\s+= "(?<path>[^"]+)"$/

    def self.parse(text) = text.to_enum(:scan, DECLARED).map { Regexp.last_match }.map { { "name" => File.basename(_1[:path], ".vmdk"), "size_gb" => _1[:size].to_i, "path" => _1[:path] } }

    def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/volumes_#{name}.tf"

    def path = self.class.path_for(tenant, name)

    def declarations = volumes.map { [ "resource", %(vsphere_virtual_disk" "#{InstanceFile.volume_resource(_1['path'])}) ] }

    def content = Header.wrap(body)

    def body = volumes.map { InstanceFile.volume_block(_1) }.join("\n")
  end
end
