module Generated
  # One instance's Terraform file (ADR 0004): a call to modules/vm and the instance's address as an output, in the shape
  # the six hand-written files already have. Rendered from an instance's values; terraform fmt leaves it unchanged.
  # Since VM-ONE-SHAPE (ADR 0023 point 9) every file calls the one modules/vm, created, imported or moved alike.
  class InstanceFile
    # A DNS label and an HCL identifier, as modules/vm validates its name: at least two characters, no hyphen at the end
    # (review R87-2).
    NAME = /\A[a-z][a-z0-9-]{0,61}[a-z0-9]\z/
    # Declared by every tenant root's providers.tf.
    RESERVED = %w[placement].freeze
    # The port groups modules/placement looks up, as its network_ids output's keys (a spec keeps them equal). A file is
    # rendered for any of them, so changing console.yml's list never breaks a change already made (R124-2).
    PLACEMENT_NETWORKS = %w[public protected private].freeze
    # A VM on a tenant's port group (ACCESS-SEGMENTS, ADR 0021): modules/placement's tenant_network_id. Every VM requested
    # now goes there; the legacy networks stay for VMs made before.
    TENANT = "tenant".freeze
    # Of a tenant with rails of its own (ADR 0026), the rail by its posture: modules/placement's rail_network_ids.
    RAILS = Tenants::POSTURES
    # Without console.yml's networks (#50), the two the console has always offered.
    DEFAULT_NETWORKS = { "public" => "Public", "protected" => "Protected" }.freeze
    GUEST_ID = /\A[A-Za-z0-9_]{1,64}\z/
    # An OVA on the worker's volume (P2-REQUEST): an absolute path, no "..", nothing to escape.
    IMAGE = %r{\A/(?!.*\.\./)[A-Za-z0-9._/-]{1,250}\.ova\z}
    # The disk's label as the VM's state holds it, which modules/vm validates: a VM created from an image has "disk0", and
    # an imported or moved one vSphere's own "Hard disk 1" (VM-ONE-SHAPE spike, #239). The provider matches disks by
    # label, so it is read from state, never guessed.
    DISK_LABELS = [ "disk0", "Hard disk 1" ].freeze
    # A VM the console requests is created from an image, and its disk labelled so.
    CREATED_DISK_LABEL = "disk0".freeze
    # A volume's name (ADR 0017): lower case letters, digits and hyphens, 1 to 12 of them, so its filesystem label
    # opw-<name> fits ext4's 16 characters. modules/vm validates the same.
    VOLUME_NAME = /\A[a-z](?:[a-z0-9-]{0,10}[a-z0-9])?\z/
    # Its disk file on the datastore: volumes/<the instance it was added to>/<name>.vmdk, kept when it is attached to
    # another instance.
    VOLUME_PATH = %r{\Avolumes/(?<origin>[a-z][a-z0-9-]{0,61}[a-z0-9])/(?<name>[a-z](?:[a-z0-9-]{0,10}[a-z0-9])?)\.vmdk\z}
    # The rebuild marker: a change's id, as modules/vm validates it.
    REBUILD = /\A[1-9][0-9]{0,18}\z/
    # A static MAC address the console assigns (MacAddress; owner, 2026-12-21): in ESXi's static range, 00:50:56:00:00:00
    # to 00:50:56:3f:ff:ff, in lowercase. ESXi refuses any other static address, such as the 00:0c:29 ones it generates,
    # when the VM powers on. modules/vm validates the same.
    MAC_ADDRESS = /\A00:50:56:[0-3][0-9a-f]:[0-9a-f]{2}:[0-9a-f]{2}\z/
    # The SCSI units a volume can take on the first controller: 0 is the system disk's, 7 the controller's own.
    VOLUME_UNITS = [ *1..6, *8..15 ].freeze

    attr_reader :tenant, :name

    # tenant: the key of the tenant whose root holds the file. num_cpus, memory_mb and disk_gb: the size. network: which
    # of the root's port groups (modules/placement): its tenant's, or a legacy one.
    # rail: its tenant's rail, by posture; nil, for a tenant without rails of its own.
    # guest_id: as vSphere knows the OS. dns_zone: the Cloudflare zone of its record, by name, which modules/vm looks up
    # (VM-DNS-ZONE, ADR 0023 point 6); nil only to read a change recorded before it again (its file had
    # zone_id = var.cloudflare_zone_id), and such a file is never written (writable?, Writer). dns_name: the record's name
    # when it isn't <name>-vm, so of every VM requested since HOSTNAME-FIELD, whose record is its name. fleet_agent: true or false only for a file written before FLEET-AGENT-SERVICE, which kept
    # the line (modules/vm ignores it now), so its file renders byte for byte as main has it; nil, and no line, for every
    # other. Whether a VM has the agent is whether its services file lists it.
    # image_ovf: for a VM the console requests (P2-REQUEST), the image it is created from, kept as a literal so a later
    # default image changes no existing VM; it boots through cloud-init. Without it, no source: an imported or moved VM (#102).
    # disk_label: one of DISK_LABELS, required for every file written; nil only to read a change recorded before
    # VM-ONE-SHAPE again, which renders the form of then (modules/vm/imported for a VM without image_ovf, no disk_label)
    # and is never written (writable?).
    # disk_uuid: true sets modules/vm's enable_disk_uuid (disk.EnableUUID), for every VM requested since VOLUME-DISKS and
    # any with a volume; nil, and no line, for a file written before. volumes: the instance's volumes (ADR 0017), each a
    # hash of name, size_gb, unit (its SCSI unit, fixed once) and path (its disk file), or none. Each is declared in this
    # file as a vsphere_virtual_disk with prevent_destroy, named for its file, and attached by the module.
    # rebuild: the rebuild marker (ADR 0017, VOLUME-REBUILD), the id of the change that last rebuilt the instance, as a
    # string; nil, and no line, for one never rebuilt. Only a VM created from an image has one. Every later file keeps it
    # as it is: a marker that changes or goes replaces the VM.
    # mac_address: the network card's static MAC address, which the console assigns (MacAddress; owner, 2026-12-21) to a
    # new instance at its request, and to an existing one at its first rebuild; nil, and no line, for one never given
    # one, whose NIC ESXi addresses as before. Kept by every later file, so every rebuild keeps it.
    # moved_from: the name a rename takes it from (INSTANCE-RENAME), which its file says in a moved block; nil for every
    # other file, so the file's next write leaves the block out.
    def initialize(tenant:, name:, num_cpus:, memory_mb:, disk_gb:, guest_id:, dns_zone: nil, network: "public", dns_name: nil, fleet_agent: nil, image_ovf: nil,
                   disk_label: nil, disk_uuid: nil, volumes: nil, rebuild: nil, mac_address: nil, moved_from: nil, rail: nil)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless NAME.match?(name.to_s)
      raise ArgumentError, "#{name} is reserved" if RESERVED.include?(name)
      raise ArgumentError, "unknown network #{network.inspect}" unless [ *PLACEMENT_NETWORKS, TENANT ].include?(network)
      raise ArgumentError, "rail must be #{RAILS.join(', ')}, on the tenant's network" unless rail.nil? || (network == TENANT && RAILS.include?(rail))
      raise ArgumentError, "guest_id must be a vSphere guest ID" unless GUEST_ID.match?(guest_id.to_s)
      raise ArgumentError, "dns_zone must be a DNS zone name, as hostilecity.net" unless dns_zone.nil? || Integrations::Catalog::DOMAIN.match?(dns_zone)
      raise ArgumentError, "dns_name must be a lowercase DNS label" unless dns_name.nil? || NAME.match?(dns_name)
      raise ArgumentError, "fleet_agent must be true, false or nil" unless [ true, false, nil ].include?(fleet_agent)
      raise ArgumentError, "image_ovf must be an absolute path to an .ova" unless image_ovf.nil? || IMAGE.match?(image_ovf)
      raise ArgumentError, "disk_label must be #{DISK_LABELS.map(&:inspect).join(' or ')}" unless disk_label.nil? || DISK_LABELS.include?(disk_label)
      raise ArgumentError, "disk_uuid must be true or nil" unless [ true, nil ].include?(disk_uuid)
      raise ArgumentError, "rebuild must be a change's id" unless rebuild.nil? || (rebuild.is_a?(String) && REBUILD.match?(rebuild))
      raise ArgumentError, "only an instance created from an image is rebuilt" if rebuild && image_ovf.nil?
      raise ArgumentError, "mac_address must be a static MAC address from 00:50:56:00:00:00 to 00:50:56:3f:ff:ff" unless mac_address.nil? || (mac_address.is_a?(String) && MAC_ADDRESS.match?(mac_address))

      raise ArgumentError, "moved_from must be another instance's name" unless moved_from.nil? || (NAME.match?(moved_from.to_s) && moved_from != name)

      @volumes = self.class.volumes(volumes)
      raise ArgumentError, "an instance with a volume sets disk_uuid" if @volumes.any? && !disk_uuid

      @tenant = tenant
      @name = name
      @moved_from = moved_from
      @dns_zone = dns_zone
      @dns_name = dns_name
      @image_ovf = image_ovf
      @disk_label = disk_label
      @arguments = {
        "name" => quoted(name),
        "placement" => "module.placement.placement",
        "network_id" => if rail then "module.placement.rail_network_ids.#{rail}" else network == TENANT ? "module.placement.tenant_network_id" : "module.placement.network_ids.#{network}" end,
        "num_cpus" => whole(num_cpus, 1..256),
        "memory" => whole(memory_mb, 256..4_194_304),
        "disk_gb" => whole(disk_gb, 1..65_536),
        "disk_label" => disk_label && quoted(disk_label),
        "guest_id" => quoted(guest_id),
        "ovf_path" => image_ovf && quoted(image_ovf),
        **(dns_zone ? { "dns_zone" => quoted(dns_zone) } : { "zone_id" => "var.cloudflare_zone_id" }),
        "dns_name" => dns_name && quoted(dns_name),
        "guestinfo" => image_ovf && "module.#{cloud_init_name}.guestinfo",
        "fleet_agent" => fleet_agent&.to_s,
        "enable_disk_uuid" => disk_uuid&.to_s,
        "rebuild" => rebuild && quoted(rebuild),
        "mac_address" => mac_address && quoted(mac_address)
      }.compact
    end

    # Volumes as the file takes them, checked and in unit order: [{ "name", "size_gb", "unit", "path" }], or none; with
    # "create_directories" => false for one whose folder the worker makes (volume_values).
    def self.volumes(list)
      volumes = Array(list).map do |volume|
        raise ArgumentError, "a volume is a hash of name, size_gb, unit and path" unless volume.is_a?(Hash)

        volume_values(volume, "unit").tap { check_volume(_1) }
      end
      %w[name unit path].each { |key| raise ArgumentError, "two volumes share a #{key}" unless volumes.map { _1[key] }.uniq.size == volumes.size }
      volumes.sort_by { _1["unit"] }
    end

    # A volume's values as its block takes them. create_directories, whether Terraform makes the volume's folder, belongs to
    # the volume for good: a change of it would replace the disk. Every one from before 2026-12-23 has true, which is what
    # leaving it out says, so their files stay as they are. A new one has false: the provider fails when the folder is
    # there already (hashicorp/vsphere 2.12.0's isAlreadyExists doesn't know the host's message), as it is for an
    # instance's second volume, so the worker makes it (Runs::VolumeFolders).
    def self.volume_values(volume, *more)
      volume.to_h.stringify_keys.slice("name", "size_gb", "path", *more, "create_directories").reject { |key, value| key == "create_directories" && [ nil, true ].include?(value) }
    end

    def self.check_volume(volume)
      raise ArgumentError, "a volume's create_directories is true or false" unless [ nil, false ].include?(volume["create_directories"])
      raise ArgumentError, "a volume's name is 1 to 12 lowercase letters, digits and hyphens" unless VOLUME_NAME.match?(volume["name"].to_s)
      raise ArgumentError, "a volume's size is a whole number of GB from 1 to 65536" unless volume["size_gb"].is_a?(Integer) && volume["size_gb"].between?(1, 65_536)
      raise ArgumentError, "a volume's unit is 1 to 6 or 8 to 15" unless VOLUME_UNITS.include?(volume["unit"])

      path = VOLUME_PATH.match(volume["path"].to_s)
      raise ArgumentError, "a volume's path is volumes/<instance>/<name>.vmdk, named as the volume" unless path && path[:name] == volume["name"]
    end

    # A volume's own disk file (ADR 0017): never destroyed by a plan, only by its own Delete, which drops the block. Here
    # and in a retired instance's volumes file (VolumesFile), so it reads the same wherever it is declared.
    def self.volume_block(volume)
      arguments = { "size" => volume["size_gb"].to_s, "vmdk_path" => volume["path"].to_json, "datacenter" => "module.placement.volume_datacenter",
                    "datastore" => "module.placement.volume_datastore", "type" => "thin".to_json, "create_directories" => (volume["create_directories"] != false).to_s }
      width = arguments.keys.map(&:length).max
      <<~HCL
        resource "vsphere_virtual_disk" "#{volume_resource(volume['path'])}" {
        #{arguments.map { |key, value| "  #{key.ljust(width)} = #{value}" }.join("\n")}

          lifecycle {
            prevent_destroy = true
          }
        }
      HCL
    end

    # A volume's vsphere_virtual_disk, named for its file (volumes/<origin>/<name>.vmdk is <origin>_<name>), so its address
    # stays the same wherever it is attached. Instance and volume names have no underscore, so it reads one way only.
    def self.volume_resource(path)
      match = VOLUME_PATH.match(path) or return nil
      "#{match[:origin]}_#{match[:name]}"
    end

    # The networks a request may choose, key => label: console.yml's networks, each one placement has (R124-1), else
    # public and protected. Checked at boot too (config/initializers/console_networks.rb).
    def self.networks
      configured = Rails.configuration.x.console[:networks].presence
      return DEFAULT_NETWORKS unless configured

      configured.to_h { |key, label| [ key.to_s, label.to_s ] }.tap do |networks|
        unknown = networks.keys - PLACEMENT_NETWORKS
        raise ArgumentError, "console.yml networks: #{unknown.join(', ')} isn't a network modules/placement has" if unknown.any?
      end
    end

    def path = Writer.path_for(tenant, name)

    def output_name = "#{name}-ipv4"

    def requested? = !@image_ovf.nil?

    # Whether it may be written: a file without its zone is the form from before VM-DNS-ZONE, and one without its disk
    # label the form from before VM-ONE-SHAPE, kept only to read old changes again (their pages, update!). Roots no longer declare var.cloudflare_zone_id, and modules/vm/imported is gone.
    def writable? = !@dns_zone.nil? && !@disk_label.nil?

    # Which form it misses, for the Writer's refusal: :no_zone or :no_disk_label, or nil when writable.
    def unwritable_reason
      return :no_zone if @dns_zone.nil?

      :no_disk_label if @disk_label.nil?
    end

    def cloud_init_name = "#{name}_cloud_init"

    # What this file declares, which no other file of its root may (Writer).
    def declarations
      [ [ "module", name ], [ "output", output_name ] ] + (requested? ? [ [ "module", cloud_init_name ] ] : []) +
        @volumes.map { [ "resource", %(vsphere_virtual_disk" "#{self.class.volume_resource(_1['path'])}) ] }
    end

    # An instance's full DNS name from its file's values ("write", as a change records them), or nil for a file from before
    # VM-DNS-ZONE, which names no zone.
    def self.full_dns_name(values)
      values["dns_zone"] && "#{values['dns_name'] || "#{values.fetch('name')}-vm"}.#{values['dns_zone']}"
    end

    def content = Header.wrap(body)

    # form: how it was written before: :no_key (without the line that reads its deploy key), or :no_zone (that, and before
    # cloud-init was always given the zone). nil: as it is written now.
    def body(form: nil)
      found = [ (cloud_init_block(form) if requested?), <<~HCL, *@volumes.map { self.class.volume_block(_1) } ].compact.join("\n")
        module "#{name}" {
          source = "../../modules/#{requested? || @disk_label ? 'vm' : 'vm/imported'}"

        #{aligned(@arguments)}#{volume_arguments}
        }

        output "#{output_name}" {
          value = module.#{name}.ipv4
        }
      HCL
      @moved_from ? found + Moved.block(@moved_from, name) : found
    end

    # The body as the console wrote it before: cloud-init without the instance's deploy key, and before that without its zone
    # too, unless it has a DNS name of its own. Such a file on main is still the console's (Runs::InstanceSync), and its next
    # change writes the form above.
    def former_bodies = %i[no_key no_zone].map { body(form: _1) }

    # Its deploy key's public half (DEPLOY-KEY-INSTANCE, ADR 0013), beside this file in its root. Not every instance has one.
    def self.key_file(name) = "instance_#{name}.deploy.pub"

    private

    def cloud_init_block(form)
      # No fleet agent at first boot (FLEET-AGENT-SERVICE): the worker's Ansible run installs it as a service.
      # Its volumes too (VOLUME-DISKS): at first boot, cloud-init formats and mounts them as the volumes step does.
      # Its zone too, and its DNS name when it isn't <name>-vm, for the full name first boot gives it (INSTANCE-RENAME).
      dns = @dns_zone && (@dns_name || form != :no_zone) ? { "dns_name" => @dns_name && quoted(@dns_name), "domain" => quoted(@dns_zone) }.compact : {}
      arguments = { "hostname" => quoted(name), **dns, "admin_user" => "var.admin_user", "ssh_keys" => form ? "var.admin_ssh_public_keys" : ssh_keys }
      volumes = @volumes.empty? ? "" : "\n\n  volumes = {\n#{aligned(@volumes.to_h { [ _1['name'], _1['unit'].to_s ] }, indent: '    ')}\n  }"
      <<~HCL
        module "#{cloud_init_name}" {
          source = "../../modules/cloud-init"

        #{aligned(arguments)}#{volumes}
        }
      HCL
    end

    # The keys every instance gets, and its own deploy key. fileset, as file() stops the plan of the whole root once the key is
    # removed. It is read by first boot alone: an instance that exists ignores it (modules/vm's tests/deploy_key.tftest.hcl).
    def ssh_keys
      %(concat(var.admin_ssh_public_keys, [for key in fileset(path.module, "#{self.class.key_file(name)}") : trimspace(file("${path.module}/${key}"))]))
    end

    def aligned(arguments, indent: "  ")
      width = arguments.keys.map(&:length).max
      arguments.map { |key, value| "#{indent}#{key.ljust(width)} = #{value}" }.join("\n")
    end

    # The module's volume_units and volume_paths, each volume's file by reference, so Terraform creates it before the
    # VM attaches it. Literal units, so a plan's configuration reads them back (TerraformPlan#declared).
    def volume_arguments
      return "" if @volumes.empty?

      units = @volumes.to_h { [ _1["name"], _1["unit"].to_s ] }
      paths = @volumes.to_h { [ _1["name"], "vsphere_virtual_disk.#{self.class.volume_resource(_1['path'])}.vmdk_path" ] }
      "\n\n  volume_units = {\n#{aligned(units, indent: '    ')}\n  }\n  volume_paths = {\n#{aligned(paths, indent: '    ')}\n  }"
    end

    # Every value is validated above, so quoting needs no escapes; to_json is HCL's string syntax for these.
    def quoted(value) = value.to_json

    def whole(value, range)
      raise ArgumentError, "#{value.inspect} is not a whole number in #{range}" unless value.is_a?(Integer) && range.cover?(value)

      value.to_s
    end
  end
end
