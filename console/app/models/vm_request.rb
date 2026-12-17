# Request a VM (P2-REQUEST, FR-2.2, AC-2.1; mockup request.html): the form's values, checked, and turned into a change
# request with one generated file (ChangeRequest.propose!). Name, tenant, size from the catalog or custom, disk, and the
# fleet agent, opt-in: the worker then pre-registers the host in fleet-cmdb through its operator API before the pull
# request opens (ADR 0015), so nobody pastes a token. The image is the default (Phase 3 brings choices); services and
# backups arrive with Phases 4 and 5.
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
# (Runs::ServiceInstallJob). The fleet agent is its card too, still installed by cloud-init at first boot (ADR 0008).
class VmRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  include SizeFields

  CUSTOM = SizeFields::CUSTOM
  # The family requests create VMs in until the OS choice arrives (UBI-REQUEST): Debian 13, the one that builds.
  FAMILY = "debian13".freeze

  attribute :tenant, :string # the new tenant's key, which is its name
  attribute :name, :string
  attribute :dns_zone, :string
  attribute :size, :string # an InstanceType id, or "custom"
  attribute :vcpus, :integer
  attribute :memory_gb, :integer
  attribute :disk_gb, :integer
  attribute :fleet_agent, :boolean, default: false
  attribute :accept_warning, :boolean, default: false

  validates :tenant, inclusion: { in: ->(_) { Tenants::Roots.tenants }, message: "isn't a tenant" }
  validate :tenant_has_room
  validate :name_is_free
  validate :dns_zone_is_offered
  validate :size_is_known
  validate :fleet_agent_offered
  validate :fleet_cmdb_set_up_for_agent, if: -> { errors[:fleet_agent].none? }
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

  # The cards the step offers: every catalog entry that isn't part of another, in the marketplace's order. Before a plan
  # has recorded the catalog, the fleet agent's alone: cloud-init installs it, so it needs no catalog (ADR 0008).
  def service_cards
    return [ FLEET_AGENT ] unless catalog

    catalog.cards.sort_by { [ ServiceCatalog::CATEGORIES.keys.index(_1.category) || 99, _1.title ] }
  end

  FLEET_AGENT = ServiceCatalog::Entry.new(name: "fleet_agent", title: "Fleet agent", version: 1, description: "fleet-cmdb's agent, installed on first boot by cloud-init.",
                                          installed_by: "cloud-init", depends_on: [], inputs: {}, ports: [], check: "", uninstall: "", category: "agents", icon: "agent", part_of: nil)

  # The services ticked, which Ansible installs.
  def chosen = catalog ? Array(@service_selected).select { catalog.entries[_1]&.card? && catalog.entries[_1].ansible? } : []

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
    found.keys.each do |name|
      next unless catalog.parts_of(name).map(&:name).include?(ServicesRequest::BACKUP_ROLE)

      backup = ServicesRequest.backup_inputs(backups, found[name])
      found[ServicesRequest::BACKUP_ROLE] = backup if backup
    end
    found
  end

  # Why the image family's VMs can't have the fleet agent, or nil (ADR 0020): no agent release supports it yet.
  def self.fleet_agent_refusal(family = FAMILY)
    found = ImageFamilies[family]
    "No agent release supports #{found&.label || family} yet." if found.nil? || found.fleet_agent_since.nil?
  end

  def name = super.to_s.strip.downcase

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

  # Creates the change and starts its first run: the propose run, or with the agent the fleet-cmdb pre-registration
  # (ChangeRequest.propose!). Returns the change, or nil when the form has errors.
  def submit!(actor:)
    return nil unless valid?

    under_request_lock do
      Image.lock_use! # the image read here stays current until the change exists (R114-6)
      values = { "name" => name, "network" => Generated::InstanceFile::TENANT, "num_cpus" => resources[:vcpus], "memory_mb" => resources[:memory_gb] * 1024, "disk_gb" => resources[:disk_gb],
                 "guest_id" => ImageFamilies.fetch(FAMILY).guest_id, "dns_zone" => chosen_zone, "fleet_agent" => fleet_agent, "image_ovf" => self.class.image[:ovf_path],
                 "disk_label" => Generated::InstanceFile::CREATED_DISK_LABEL } # created from the image (VM-ONE-SHAPE)
      files = [ { "write" => values } ]
      files << { "services" => { "name" => name, "services" => services } } if services.any?
      title = "Request #{name} in #{Tenants::Roots.label(tenant)}#{" with #{services.keys.join(', ')}" if services.any?}"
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

  # Where a name is used now, in any tenant (ADR 0023 point 8): a current instance, or a pending request or move. nil
  # when it's free. The database's unique index on current instances' names backs it against a race.
  def self.name_holder(name)
    Instance.current.find_by(name:) ||
      ChangeRequest.holding.where(kind: %w[request move]).where("target_path LIKE ?", "%/#{ChangeRequest.sanitize_sql_like("instance_#{name}.tf")}").order(:id).first
  end

  private

  # Checked again under the request lock, with what was found the first time forgotten.
  def reset_checks
    super if defined?(super)
    @tenant_record = nil
    @name_holder = nil
    @zones = nil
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
    when ChangeRequest then return errors.add(:name, :taken, message: "#{name} is already requested in tenant #{Tenants::Roots.label(@name_holder.root)} (change ##{@name_holder.id})")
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

  # The worker pre-registers the host with the fleet-cmdb integration's service credential (ADR 0015).
  def fleet_cmdb_set_up_for_agent
    return if !fleet_agent || Integrations::FleetCmdb.ready?

    errors.add(:fleet_agent, "needs fleet-cmdb set up in Settings, Integrations, and fleet_cmdb_dashboard_url in config/console.yml: the console " \
                             "pre-registers the host through its operator API")
  end

  def fleet_agent_offered
    reason = self.class.fleet_agent_refusal if fleet_agent
    errors.add(:fleet_agent, "isn't offered: #{reason}") if reason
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
