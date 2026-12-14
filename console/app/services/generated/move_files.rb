module Generated
  # The two files a move writes beside the VM's instance files (TENANT-MOVE, ADR 0023 point 5, amending ADR 0004), each
  # with the generated header (FR-2.4), and deleted again by the move's tidy change once it's applied:
  #
  # - ImportFile, <target root>/import_<vm>.tf: imports the VM and its DNS record into the target's state, in the same
  #   reviewed apply that moves its network card (step 1).
  # - RemovedFile, <source root>/removed_<vm>.tf: takes module.<vm> out of the source's state without destroying it
  #   (step 2).
  #
  # Both are written so terraform fmt leaves them as they are.
  module MoveFiles
    NAME = /[a-z][a-z0-9-]{0,61}[a-z0-9]/
    ROOT = %r{tf-config/(?:projects|tenants)/[a-z][a-z0-9-]{0,23}}
    # vSphere's inventory path of a VM on a standalone ESXi host (no vCenter): the provider's import ID.
    VM_ID = "/ha-datacenter/vm/%s".freeze
    # Cloudflare's import ID for a record (provider ~> 4.0): <zone id>/<record id>, both 32 hex digits.
    RECORD_ID = %r{\A\h{32}/\h{32}\z}

    # The two addresses a move imports, as the one VM shape has them (VM-ONE-SHAPE).
    def self.vm_address(name) = "module.#{name}.vsphere_virtual_machine.this"

    def self.record_address(name) = "module.#{name}.cloudflare_record.this[0]"

    def self.addresses(name) = [ vm_address(name), record_address(name) ]

    def self.check!(tenant, name)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless InstanceFile::NAME.match?(name.to_s)
    end

    class ImportFile
      PATH = %r{\A(?<root>#{ROOT.source})/import_(?<name>#{NAME.source})\.tf\z}

      attr_reader :tenant, :name, :record_id

      # tenant: the target's key. record_id: the record's import ID, read from the source's state when the move is proposed;
      # nil until then (only the path is known), and such a file is never written.
      def initialize(tenant:, name:, record_id: nil)
        MoveFiles.check!(tenant, name)
        raise ArgumentError, "record_id must be <zone id>/<record id>" unless record_id.nil? || RECORD_ID.match?(record_id.to_s)

        @tenant, @name, @record_id = tenant, name, record_id
      end

      def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/import_#{name}.tf"

      def path = self.class.path_for(tenant, name)

      def declarations = []

      def writable? = !record_id.nil?

      def unwritable_reason = :no_record_id

      def ids = { MoveFiles.vm_address(name) => format(VM_ID, name), MoveFiles.record_address(name) => record_id }

      def content = Header.wrap(body)

      def body
        ids.map { |to, id| "import {\n  to = #{to}\n  id = #{id.to_json}\n}\n" }.join("\n")
      end
    end

    class RemovedFile
      PATH = %r{\A(?<root>#{ROOT.source})/removed_(?<name>#{NAME.source})\.tf\z}

      attr_reader :tenant, :name

      # tenant: the source's key.
      def initialize(tenant:, name:)
        MoveFiles.check!(tenant, name)
        @tenant, @name = tenant, name
      end

      def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/removed_#{name}.tf"

      def path = self.class.path_for(tenant, name)

      def declarations = []

      def content = Header.wrap(body)

      def body
        <<~HCL
          removed {
            from = module.#{name}

            lifecycle {
              destroy = false
            }
          }
        HCL
      end
    end
  end
end
