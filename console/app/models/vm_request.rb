# Request a VM (P2-REQUEST, FR-2.2, AC-2.1; mockup request.html): the form's values, checked, and turned into a change
# request with one generated file (ChangeRequest.propose!). Name, tenant, size from the catalog or custom, disk, and
# services. The image is the default (Phase 3 brings choices).
#
# The VM is made in a new tenant (ACCESS-SEGMENTS, ADR 0021, ADR 0023 point 4), written into that tenant's own root: the
# tenant must be ready, its root written, and an address left in its /28; there's no network to choose. No new VM goes
# into a legacy tenant or onto a legacy /24. Its name is unique across every tenant (ADR 0023 point 8).
#
# Its record's DNS zone is chosen per VM (VM-DNS-ZONE, ADR 0023 point 6) from the zones the Cloudflare integration's last
# passing check reached (Integrations::Cloudflare), and kept for the VM's life: resizes and moves never offer it.
#
# Its Services step (SERVICES-MARKETPLACE; mockup services-v3-request.html) picks any catalog service Ansible installs,
# with its inputs, and adds what each needs (locked, with the reason). They are written to the VM's services file in the
# same change, checked with the catalog like any services file, and installed after the apply creates the VM
# (Runs::ServiceInstallJob). The fleet agent is a card like the others (FLEET-AGENT-SERVICE), installed by the same run
# with a one-time token the worker gets from fleet-cmdb then; it isn't offered where the image family has no agent release.
#
# Its optional Volumes step (VOLUME-DISKS part 4, ADR 0017's amendments; mockup request-volumes.html) adds new volumes,
# each a name and a size, and attaches unattached volumes of the tenant's own root, each mounted at /srv/<name>. They are
# all in the same change: new ones are created with the instance, attached ones move from their retired instance's
# volumes file into its file, each at the next free SCSI unit, and cloud-init formats and mounts them at first boot. The
# instance has disk UUIDs from its creation, so nothing powers off. The checks are Add's and Attach's on Disks
# (VolumeRequest).
class VmRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  include SizeFields

  CUSTOM = SizeFields::CUSTOM
  # The family requests create VMs in until the OS choice arrives (UBI-REQUEST): Debian 13, the one that builds.
  FAMILY = "debian13".freeze
  # The most volumes an instance takes: one per SCSI unit a volume can have.
  MAX_VOLUMES = Generated::InstanceFile::VOLUME_UNITS.size

  attribute :tenant, :string # the new tenant's key, which is its name
  attribute :name, :string
  attribute :dns_zone, :string
  attribute :size, :string # an InstanceType id, or "custom"
  attribute :vcpus, :integer
  attribute :memory_gb, :integer
  attribute :disk_gb, :integer
  attribute :accept_warning, :boolean, default: false
  attribute :volumes, default: -> { [] } # the Volumes step's new volumes: [{ "name", "size_gb" }] as typed
  attribute :attach_ids, default: -> { [] } # the unattached volumes it attaches, by id

  validates :tenant, inclusion: { in: ->(_) { Tenants::Roots.tenants }, message: "isn't a tenant" }
  validate :tenant_has_room
  validate :name_is_free
  validate :dns_zone_is_offered
  validate :size_is_known
  validate :volumes_fit
  validate :services_fit
  validate :image_is_set
  validate :fits_capacity

  # The family's promoted image (FR-3.3), else console.yml's default_image from before the first promotion, which is
  # Debian 13's.
  def self.image(family = FAMILY)
    promoted = Image.default(family)
    return { label: promoted.version, ovf_path: promoted.ova_path } if promoted

    Rails.configuration.x.console[:default_image].to_h.symbolize_keys.slice(:label, :ovf_path)
  end

  def self.image_set? = image[:ovf_path].to_s.match?(Generated::InstanceFile::IMAGE)

  # The Services step's fields: selected ({ role => "1" }), inputs ({ role => { input => text } }) and backups (method,
  # interval, at), as ServicesRequest takes them.
  def services=(form)
    form = form.to_h.stringify_keys
    @service_selected = form["selected"].to_h.select { |_, on| on.to_s == "1" }.keys.map(&:to_s)
    @service_inputs = form["inputs"].to_h
    backups = form["backups"].to_h.stringify_keys
    # The step's one select says the method and, for pg_dump, how often ("pg_dump:weekly").
    method, interval = backups.delete("choice").to_s.split(":", 2)
    @service_backups = backups.slice(*ServicesRequest::BACKUP_DEFAULTS.keys).merge({ "method" => method.presence, "interval" => interval.presence }.compact)
  end

  # The catalog as the worker last recorded it from main, or nil before a plan has recorded one.
  def catalog
    return @catalog if defined?(@catalog)

    @catalog = begin
      StoredCatalog.catalog
    rescue ServiceCatalog::Invalid
      nil
    end
  end

  # The cards the step offers: every catalog entry Ansible installs that isn't part of another, in the marketplace's
  # order. None before a plan has recorded the catalog. Not Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE): its tunnel is
  # Terraform of its own, created by its install's change once the instance exists, from its Services tab. Nor the GitHub
  # runner (RUNNER-REGISTRATION-SCOPE): its target is chosen from the GitHub App's installations, on its Services tab.
  def service_cards
    return [] unless catalog

    catalog.cards.select { _1.ansible? && !_1.tunnel? && !_1.runner? }.sort_by { [ ServiceCatalog::CATEGORIES.keys.index(_1.category) || 99, _1.title ] }
  end

  # Why the step doesn't offer entry for the VM's image family, or nil (ADR 0020): the fleet agent where no agent release
  # supports the family.
  def self.gated(entry) = entry.family_refusal(FAMILY)

  # The services ticked, which Ansible installs, where the family allows them.
  def chosen
    return [] unless catalog

    Array(@service_selected).select { (entry = catalog.entries[_1]) && entry.card? && entry.ansible? && !entry.tunnel? && !entry.runner? && self.class.gated(entry).nil? }
  end

  # The dependencies the services ticked add: { role => the title of the first service that needs it }.
  def locked
    chosen.each_with_object({}) do |name, found|
      ServicesRequest.dependencies(catalog, [ name ]).each { found[_1] ||= catalog.fetch(name).title unless chosen.include?(_1) }
    end
  end

  def picked?(name) = chosen.include?(name) || locked.key?(name)

  # The backup choice as the step shows it: pg_dump weekly at 03:00 unless chosen otherwise.
  def backups = ServicesRequest::BACKUP_DEFAULTS.merge(@service_backups.to_h.compact_blank)

  # An input's value as typed, for the step's fields.
  def typed(service, input) = @service_inputs.to_h.dig(service, input)

  # { role => inputs } for the services file: the services ticked with what they need, and PostgreSQL's backups.
  def services
    return {} if chosen.empty?

    names = ServicesRequest.dependencies(catalog, chosen) | chosen
    found = names.index_with { ServicesRequest.parse_inputs(catalog, _1, @service_inputs) }
    agent = found[ServiceCatalog::FLEET_AGENT]
    found[ServiceCatalog::FLEET_AGENT] = agent.merge("version" => agent_releases.latest) if agent && agent["version"].blank? && agent_releases.latest
    found.keys.each do |name|
      next unless catalog.parts_of(name).map(&:name).include?(ServicesRequest::BACKUP_ROLE)

      backup = ServicesRequest.backup_inputs(backups, found[name])
      found[ServicesRequest::BACKUP_ROLE] = backup if backup
    end
    found
  end

  # The fleet agent releases the step offers, the latest first (Integrations::FleetReleases, owner 2026-12-17), read once;
  # none, saying why, while fleet-cmdb isn't set up.
  def agent_releases = (@agent_releases ||= Integrations::FleetReleases.for_install(family: FAMILY))

  def name = super.to_s.strip.downcase

  # The Volumes step's rows as the form shows them: [{ "name", "size_gb" }], the name stripped and the size as typed.
  def volume_rows = Array(volumes).map { |row| row.to_h.stringify_keys.then { { "name" => _1["name"].to_s.strip, "size_gb" => _1["size_gb"].to_s.strip } } }

  # The new volumes asked for: the rows with anything typed (Add volume's empty row asks for nothing).
  def new_volumes = volume_rows.reject { _1.values.all?(&:empty?) }

  # The names of the volumes the instance gets, new and attached: where the Services step can place a path (VOLUME-ROLES).
  def volume_names = new_volumes.map { _1["name"] }.grep(Generated::InstanceFile::VOLUME_NAME) + attached.map(&:name)

  # The unattached volumes the step attaches: of the tenant's own root only (owner, 2026-12-20), as asked.
  def attached
    return @attached if defined?(@attached)

    ids = Array(attach_ids).map(&:to_s).grep(/\A\d{1,18}\z/).map(&:to_i).uniq
    @attached = ids.empty? ? [] : Volume.unattached.where(id: ids, tenant:).order(:name, :path).to_a
  end

  # What the step can still attach: the tenant's unattached volumes, not attached already, whose volumes file no other
  # change has open.
  def attachable
    return [] if tenant.blank?

    found = Volume.unattached.where(tenant:).where.not(volumes_file: nil).where.not(id: attached.map(&:id)).order(:volumes_file, :name).to_a
    open = found.map(&:volumes_file).uniq.select { ChangeRequest.pending_volumes_file(tenant, _1) }
    found.reject { open.include?(_1.volumes_file) }
  end

  # Every volume the instance gets, at its SCSI unit, as its file declares it: the new ones, then the attached ones.
  def volume_values
    rows = new_volumes.map { { "name" => _1["name"], "size_gb" => _1["size_gb"].to_i, "path" => "volumes/#{name}/#{_1['name']}.vmdk" } }
    rows += attached.map(&:file_values)
    rows.zip(Generated::InstanceFile::VOLUME_UNITS).map { |row, unit| row.merge("unit" => unit) }
  end

  # The zones the form offers, or nil when Cloudflare hasn't passed a check (Integrations::Cloudflare.refusal says why).
  def zones = (@zones ||= Integrations::Cloudflare.zones&.map(&:name))

  # The zone the form shows chosen: the one asked for, else the only one offered. With more, none is.
  def chosen_zone = dns_zone.presence || (zones.first if zones&.one?)

  # When Cloudflare's last check ran, which the zones are from.
  def zones_checked_at = Integration.for("cloudflare").last_checked_at

  # The VM's DNS name as the form previews it.
  def dns_preview = "#{name.presence || '<name>'}-vm.#{chosen_zone || '<zone>'}"

  def capacity = (@capacity ||= Capacity.new)

  def capacity_result
    @capacity_result ||= resources_known? ? capacity.check(**resources) : nil
  end

  # Creates the change and starts its first run, the propose run (ChangeRequest.propose!). Returns the change, or nil when
  # the form has errors.
  def submit!(actor:)
    return nil unless valid?

    under_request_lock do
      Image.lock_use! # the image read here stays current until the change exists (R114-6)
      values = { "name" => name, "network" => Generated::InstanceFile::TENANT, "num_cpus" => resources[:vcpus], "memory_mb" => resources[:memory_gb] * 1024, "disk_gb" => resources[:disk_gb],
                 "guest_id" => ImageFamilies.fetch(FAMILY).guest_id, "dns_zone" => chosen_zone, "image_ovf" => self.class.image[:ovf_path],
                 "disk_label" => Generated::InstanceFile::CREATED_DISK_LABEL, # created from the image (VM-ONE-SHAPE)
                 "disk_uuid" => true, # disk.EnableUUID from the start, so a first volume needn't power it off (ADR 0017)
                 # A static MAC address of its own, which every rebuild keeps (VOLUME-REBUILD; owner, 2026-12-21).
                 "mac_address" => MacAddress.allocate!(tenant:, name:) }
      values["volumes"] = volume_values if volume_values.any?
      files = [ { "write" => values } ]
      files << { "services" => { "name" => name, "services" => services } } if services.any?
      files.concat(left_volumes_files)
      title = "Request #{name} in #{Tenants::Roots.label(tenant)}#{" with #{services.keys.join(', ')}" if services.any?}#{" and volumes #{volume_values.map { _1['name'] }.join(', ')}" if volume_values.any?}"
      ChangeRequest.propose!(root: tenant, title: title.first(120), files:, actor:)
    end
  end

  # Why the tenant (a Tenant, or nil) can't take a new VM now, or nil: a VM is made only in a ready new tenant whose root
  # is written, with an address left (ADR 0021 section 1, ADR 0023 points 2 and 4). Its page and the form say it.
  FULL = "is full: its /28 has room for #{Tenants::VM_ADDRESSES} instances.".freeze
  ROOT_NOT_WRITTEN = "has no instance root yet: Write its root, on its page, first.".freeze

  def self.refusal(tenant)
    return "isn't a tenant." unless tenant
    return "is a legacy tenant: it takes no new instances. Request the instance in a new tenant." if tenant.legacy?
    return "isn't ready yet (#{tenant.state.humanize(capitalize: false)}): request the instance once it is." unless tenant.ready?
    return ROOT_NOT_WRITTEN unless tenant.root_written?

    FULL if tenant.full?
  end

  # The new tenants a VM can be requested in now, and in a word or two why each other one can't, for the form's select:
  # [[key, short reason or nil]]. Legacy tenants take no VMs, so aren't offered.
  def self.tenant_choices
    Tenant.current.networked.ordered.map do |tenant|
      [ tenant.key, if !tenant.ready? then tenant.state.humanize(capitalize: false)
                    elsif !tenant.root_written? then "root not written yet"
                    elsif tenant.full? then "full"
                    end ]
    end
  end

  # The tenant the VM is made in.
  def tenant_record = (@tenant_record ||= Tenant.by_key(tenant))

  # What already holds the name when it's taken, for the form's link: an Instance, or a pending ChangeRequest. nil when free.
  attr_reader :name_holder

  # Where a name is used now, in any tenant (ADR 0023 point 8): a current instance, or a pending request, move or rename, whose
  # old name is held too until it is done (INSTANCE-RENAME). nil when it's free. except: a change that doesn't count, by
  # its id. The database's unique index on current instances' names backs it against a race.
  def self.name_holder(name, except: nil)
    changes = ChangeRequest.holding.where.not(id: except)
    Instance.current.find_by(name:) ||
      changes.where(kind: %w[request move rename]).where("target_path LIKE ?", "%/#{ChangeRequest.sanitize_sql_like("instance_#{name}.tf")}").or(changes.where(renamed_from: name)).order(:id).first
  end

  private

  # Each volumes file an attached volume leaves (VolumeRequest's Attach): written with the rest of its volumes, or with
  # none, which deletes it, and naming the files it attaches from it (attaches), which the propose run checks on main.
  def left_volumes_files
    attached.group_by(&:volumes_file).sort.map do |file, taken|
      left = Volume.unattached.where(tenant:, volumes_file: file).where.not(id: attached.map(&:id)).order(:path).map(&:file_values)
      { "volumes" => { "name" => file, "volumes" => left, "attaches" => taken.map(&:path).sort } }
    end
  end

  # Checked again under the request lock, with what was found the first time forgotten.
  def reset_checks
    super if defined?(super)
    @tenant_record = nil
    @name_holder = nil
    @zones = nil
    remove_instance_variable(:@attached) if defined?(@attached)
  end

  # The Volumes step, checked as Add and Attach are on Disks (VolumeRequest): names of 1 to 12 characters, none twice,
  # sizes from 1 to 65,536 GB, a free SCSI unit each, no new file whose path is a volume in any root (the datastore is
  # shared), and attached volumes of the tenant's own root, unattached, with their sizes known and no other change of
  # their volumes file open.
  def volumes_fit
    rows = new_volumes
    asked = Array(attach_ids).map(&:to_s).compact_blank.uniq
    return if rows.empty? && asked.empty?
    return errors.add(:volumes, "can attach only unattached volumes of #{Tenants::Roots.label(tenant)}: refresh, then choose again") if attached.size != asked.size
    return errors.add(:volumes, "can be #{MAX_VOLUMES} at most: an instance has that many SCSI units for them") if rows.size + attached.size > MAX_VOLUMES

    rows.each { |row| volume_row_fits(row) }
    names = rows.map { _1["name"] } + attached.map(&:name)
    names.select { names.count(_1) > 1 }.uniq.each { errors.add(:volumes, "has two volumes named #{_1}: a name is used once on an instance") }
    attached.each do |volume|
      next errors.add(:volumes, "can't attach #{volume.name} yet: its size or its volumes file isn't known; refresh, then choose it again") unless volume.declared_gb && volume.volumes_file.present?

      open = ChangeRequest.pending_volumes_file(volume.tenant, volume.volumes_file)
      errors.add(:volumes, "can't attach #{volume.name}: change ##{open.id} changes volumes_#{volume.volumes_file}.tf; finish it first") if open
    end
  end

  def volume_row_fits(row)
    label = row["name"].presence || "a new volume"
    return errors.add(:volumes, "#{label}: use 1 to 12 lowercase letters, digits and hyphens, starting with a letter") unless Generated::InstanceFile::VOLUME_NAME.match?(row["name"])
    return errors.add(:volumes, "#{label}: use a whole number of GB from 1 to 65,536") unless row["size_gb"].match?(/\A\d{1,5}\z/) && row["size_gb"].to_i.between?(1, 65_536)

    path = "volumes/#{name}/#{row['name']}.vmdk"
    errors.add(:volumes, "#{label}: #{path} is already a volume; choose another name") if Generated::InstanceFile::NAME.match?(name) && Volume.current.exists?(path:)
  end

  def tenant_has_room
    return unless Tenants::Roots.tenants.include?(tenant)

    reason = self.class.refusal(tenant_record)
    errors.add(:tenant, "#{Tenants::Roots.label(tenant)} #{reason}") if reason
  end

  def name_is_free
    return errors.add(:name, "must be 2 to 63 lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen") unless Generated::InstanceFile::NAME.match?(name)
    return errors.add(:name, "is reserved") if Generated::InstanceFile::RESERVED.include?(name)

    @name_holder = self.class.name_holder(name)
    case @name_holder
    when Instance then return errors.add(:name, :taken, message: "#{name} is already an instance in tenant #{@name_holder.tenant_label}")
    when ChangeRequest then return errors.add(:name, :taken, message: "#{name} is already #{@name_holder.kind == 'rename' ? 'part of a rename' : 'requested'} in tenant #{Tenants::Roots.label(@name_holder.root)} (change ##{@name_holder.id})")
    end

    # Its DNS name, another instance's or one a tunnel still sends traffic to since a rename (INSTANCE-RENAME).
    if (other = Instance.current.find_by(dns_name: dns_preview))
      return errors.add(:name, :taken, message: "#{dns_preview} is #{other.name}'s DNS name")
    elsif (held = ChangeRequest.holding_dns(dns_preview))
      return errors.add(:name, :taken, message: held.dns_refusal(dns_preview))
    end

    # A retired instance of the name kept its volumes (VOLUME-DISKS): their files are volumes/<name>/ on the datastore,
    # which every tenant shares, where the new instance's volumes would go, and a new instance never takes them back
    # unasked. The request may take them all, explicitly, in its Volumes step: then its change deletes volumes_<name>.tf
    # and nothing of the name is left kept. Any it leaves, in any root, still refuses the name.
    kept = Volume.unattached.where(volumes_file: name).where.not(id: attached.map(&:id)).order(:tenant, :name).first
    if kept
      return errors.add(:name, "#{name}'s volumes are still kept in tenant #{Tenants::Roots.label(kept.tenant)} (volumes_#{name}.tf): attach them all in step 3, delete them, " \
                               "or choose another name")
    end

    # A renamed instance keeps backing up to the folder of its first name (INSTANCE-RENAME, ADR 0018): a new one's backups
    # would go there too.
    if (other = InstanceService.backing_up_to(name).first)
      return errors.add(:name, "#{name} is where #{other.name}'s backups are kept in the bucket: choose another name")
    end

    taken = Dns.taken(name)
    errors.add(:name, "already resolves in DNS (#{taken})") if taken
  end

  # One of the zones Cloudflare's last passing check reached: the module looks it up by name, which that check proved.
  def dns_zone_is_offered
    return errors.add(:dns_zone, Integrations::Cloudflare.refusal) unless zones
    return errors.add(:dns_zone, "Choose a DNS zone") if chosen_zone.nil?

    errors.add(:dns_zone, "#{chosen_zone} isn't a zone the Cloudflare token reached at its last check: choose another") unless zones.include?(chosen_zone)
  end

  # The services chosen fit the catalog, their secrets are set, and the worker can reach the VM to install them.
  def services_fit
    return if Array(@service_selected).empty?
    return errors.add(:services, "can be chosen once a plan has recorded the catalog from main: Refresh on Instances") if catalog.nil?
    return if chosen.empty?
    return errors.add(:services, "need Instance access to be installed: set it up in Settings, Integrations") unless Integration.for("vm_access").set_up?

    if services.key?(ServicesRequest::BACKUP_ROLE) && !Integration.for("backup_bucket").set_up?
      return errors.add(:services, "backups need the Backup bucket: set it up in Settings, Integrations, or choose None")
    end
    # A placeable path goes on one of the volumes of step 3 (VOLUME-ROLES), or stays on the system disk.
    misplaced = services.flat_map { |role, inputs| catalog.fetch(role).placements.keys.filter_map { |input| [ role, input, inputs[input] ] if inputs[input] && !volume_names.include?(inputs[input]) } }
    if misplaced.any?
      role, input, volume = misplaced.first
      return errors.add(:services, "can't put #{catalog.fetch(role).placement_label(input)} on #{volume}: it isn't one of the instance's volumes in step 3")
    end
    # The worker gets the agent's token from fleet-cmdb when it installs it (FLEET-AGENT-SERVICE, ADR 0015).
    if services.key?(ServiceCatalog::FLEET_AGENT) && !Integrations::FleetCmdb.ready?
      return errors.add(:services, "the fleet agent needs fleet-cmdb set up in Settings, Integrations")
    end
    if services.key?(ServiceCatalog::FLEET_AGENT)
      problem = ServicesRequest.release_refusal(agent_releases, services.dig(ServiceCatalog::FLEET_AGENT, "version"))
      return errors.add(:services, problem.sub(/\A./, &:downcase).delete_suffix(".")) if problem
    end
    Generated::ServicesFile.new(tenant:, name:, services:, catalog:) if Generated::InstanceFile::NAME.match?(name) && Tenants::Roots.vm.include?(tenant)
    problem = ServicesRequest.secret_problem(services)
    errors.add(:services, problem) if problem
  rescue ServiceCatalog::Invalid => e
    errors.add(:services, "don't fit the catalog: #{e.message}")
  end

  def image_is_set
    errors.add(:base, "No default image is set: put the Packer OVA on the worker's volume and name it in config/console.yml") unless self.class.image_set?
  end

  def fits_capacity = warn_or_refuse(capacity_result)

  # A catalog size's disk when none is typed.
  def default_disk_gb(type) = type&.disk_gb

  # Whether <name>-vm already resolves in one of the zones (P2-REQUEST): a record Terraform doesn't manage
  # would make the apply fail, or worse, shadow it.
  module Dns
    TIMEOUT = 1 # per query
    BUDGET = 3 # for the whole check, however many zones (review R89-7)

    module_function

    def taken(name)
      zones = Array(Integration.for("cloudflare").settings["zones"]).grep(/\A[a-z0-9.-]+\z/)
      Timeout.timeout(BUDGET) do
        Resolv::DNS.open do |dns|
          dns.timeouts = TIMEOUT
          zones.each do |zone|
            host = "#{name}-vm.#{zone}"
            return host if dns.getresources(host, Resolv::DNS::Resource::IN::A).any? || dns.getresources(host, Resolv::DNS::Resource::IN::CNAME).any?
          end
        end
      end
      nil
    rescue Resolv::ResolvError, SocketError, SystemCallError, Timeout::Error
      nil # DNS that can't be asked doesn't block a request; Terraform refuses a record that exists
    end
  end
end
