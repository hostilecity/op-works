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
  validate :fleet_cmdb_set_up_for_agent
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
      ChangeRequest.propose!(root: tenant, title: "Request #{name} in #{Tenants::Roots.label(tenant)}", files: [ { "write" => values } ], actor:)
    end
  end

  # Why the tenant (a Tenant, or nil) can't take a new VM now, or nil: a VM is made only in a ready new tenant whose root
  # is written, with an address left (ADR 0021 section 1, ADR 0023 points 2 and 4). Its page and the form say it.
  FULL = "is full: its /28 has room for #{Tenants::VM_ADDRESSES} VMs.".freeze
  ROOT_NOT_WRITTEN = "has no VM root yet: Write its root, on its page, first.".freeze

  def self.refusal(tenant)
    return "isn't a tenant." unless tenant
    return "is a legacy tenant: it takes no new VMs. Request the VM in a new tenant." if tenant.legacy?
    return "isn't ready yet (#{tenant.state.humanize(capitalize: false)}): request the VM once it is." unless tenant.ready?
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
    when Instance then return errors.add(:name, :taken, message: "#{name} is already a VM in tenant #{@name_holder.tenant_label}")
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
