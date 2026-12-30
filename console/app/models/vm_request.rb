# Request instance (P2-REQUEST, FR-2.2, AC-2.1; REQUEST-STEPS, mockups request-steps-*.html): what its four steps were given
# (InstanceDraft keeps it between them), checked, and turned into a change request with one generated file
# (ChangeRequest.propose!). Operating system, name, tenant, size from the catalog or custom, disk, and services.
#
# Its operating system, an image family (UBI-REQUEST, FR-8.5, ADR 0020), comes first, and none is chosen for the person
# (OQ-14). A family that is off isn't there; one without an image, or past its support, is but can't be chosen. Nothing
# else of the step is asked, or checked, until one is. The image is the family's default when the request is sent, and the
# request keeps it (owner, 2026-12-27). A service the family doesn't have isn't offered, and goes when the family changes.
#
# Each problem belongs to one step (step_of), and check(steps) looks for those of some steps alone, so a step doesn't
# complain of a later one. A problem says where it is: row and field for a volume; service and input for a card; fix, what
# to open to put it right. Review and submit! check everything.
#
# The VM is made in a new tenant (ACCESS-SEGMENTS, ADR 0021, ADR 0023 point 4), written into that tenant's own root: the
# tenant must be ready, its root written, and an address left in its /28; there's no network to choose. No new VM goes
# into a legacy tenant or onto a legacy /24. Its name is unique across every tenant (ADR 0023 point 8).
#
# Its DNS name is its name in the domain chosen (HOSTNAME-FIELD; owner, 2026-12-23), written in its file as dns_name: an
# instance made before is <name>-vm there, which its file leaves out, and keeps it. So it can't have the name of a public
# app in that domain (HostnameUse), nor an app the instance's.
#
# Its record's domain, a DNS zone, is chosen per VM (VM-DNS-ZONE, ADR 0023 point 6) from the zones the Cloudflare integration's last
# passing check reached (Integrations::Cloudflare), and kept for the VM's life: resizes and moves never offer it.
#
# Its Services step (SERVICES-MARKETPLACE) picks any catalog service Ansible installs, with its inputs, and adds what each
# needs (locked, with the reason). They are written to the VM's services file in the same change, checked with the catalog
# like any services file, and installed after the apply creates the VM (Runs::ServiceInstallJob). The fleet agent is a card
# like the others (FLEET-AGENT-SERVICE), installed by the same run with a one-time token the worker gets from Fleet Security
# then; it isn't offered where the image family has no agent release.
#
# Each placeable path (VOLUME-ROLES) of each service the request has, one added for another too, needs its disk chosen
# when the request has a volume: nothing is put on the system disk unasked (owner, 2026-12-22). With no volume it isn't
# asked. A choice of a volume that was removed is refused until another is made.
#
# Its optional Volumes step (VOLUME-DISKS part 4, ADR 0017's amendments) adds new volumes, each a name and a size, and
# attaches unattached volumes of the tenant's own root, each mounted at /srv/<name>. They are all in the same change: new
# ones are created with the instance, attached ones move from their retired instance's volumes file into its file, each at
# the next free SCSI unit, and cloud-init formats and mounts them at first boot. The instance has disk UUIDs from its
# creation, so nothing powers off. The checks are Add's and Attach's on Disks (VolumeRequest).
class VmRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  include SizeFields

  CUSTOM = SizeFields::CUSTOM
  # The most volumes an instance takes: one per SCSI unit a volume can have.
  MAX_VOLUMES = Generated::InstanceFile::VOLUME_UNITS.size

  VOLUME_SIZES = (1..65_536)

  # The domains the list shows before Show more, and the most it has without a search.
  FIRST_ZONES = 4
  ZONES_UNSEARCHED = 5

  attribute :family, :string # an image family's key, or blank until one is chosen
  attribute :tenant, :string # the new tenant's key, which is its name
  attribute :rail, :string # of a tenant with several rails, the one it goes on, by posture (ADR 0026)
  attribute :name, :string
  attribute :dns_zone, :string
  attribute :size, :string # an InstanceType id, or "custom"
  attribute :vcpus, :integer
  attribute :memory_gb, :integer
  attribute :disk_gb, :integer
  attribute :accepted_for, :string # the size (size_key) that may go past 80% of a host's total
  attribute :given_key # the deploy key that was made or pasted for it (InstanceKey), or "none"
  attribute :volumes_accepted_for, :string # the same for its disk with its volumes (volumes_key)
  attribute :rows, default: -> { [] } # the volumes, new and attached, as InstanceDraft keeps them
  attribute :disks, default: -> { {} } # each placeable path's disk, as InstanceDraft keeps it
  attribute :reach_form # what was ticked of what its tenant can't reach yet, or nil before Services was saved (ServiceReach)
  attribute :not_names, default: -> { [] } # secret inputs ("role.input") given something that can't be a secret's name

  # Where a problem's attribute is put right. RequestLock's own refusals are on base.
  STEP_OF = { family: "instance", tenant: "instance", rail: "instance", name: "instance", dns_zone: "instance", size: "instance", vcpus: "instance", memory_gb: "instance", disk_gb: "instance", capacity: "instance",
              accept_warning: "instance", image: "instance", access: "instance", volumes: "volumes", accept_volumes: "volumes", services: "services", deploy_key: "review", base: "review" }.freeze

  # What Review showed isn't what would be requested now: another tab's save, a new image, a changed size.
  class Changed < StandardError; end

  # A path's disk: state :unmade, :system, :row (row, its volume's row) or :gone (name, the volume it was on).
  Placed = Data.define(:state, :row, :name) do
    def initialize(state:, row: nil, name: nil) = super
  end

  validate :image_is_set, :family_is_offered, if: -> { checking?("instance") }
  with_options if: -> { checking?("instance") && family.present? } do
    validates :tenant, inclusion: { in: ->(_) { Tenants::Roots.tenants }, message: ->(request, _) { request.unknown_tenant } }
    validate :tenant_has_room
    validate :rail_chosen
    validate :name_is_free
    validate :dns_zone_is_offered
    validate :size_is_known
    validate :console_can_sign_in
    validate :fits_capacity
  end
  validate :volumes_fit, :kept_volumes_are_taken, :fits_with_volumes, if: -> { checking?("volumes") }
  validate :services_fit, if: -> { checking?("services") }
  validate :deploy_key_ready, if: -> { checking?("review") }

  def self.step_of(error) = STEP_OF.fetch(error.attribute)

  # Looks for the problems of these steps alone. True when there are none.
  def check(*steps)
    @checking = steps
    valid?
  ensure
    @checking = nil
  end

  # The first of these steps with a problem, or nil.
  def first_problem(steps) = steps.find { !check(_1) }

  # The problems found on a step.
  def problems_on(step) = errors.select { self.class.step_of(_1) == step }

  # What a new VM of the family is made from ({ label:, ovf_path:, built_at: }), or nil: its promoted image (FR-3.3), else
  # console.yml's default_image from before the first promotion. None while the family is off.
  def self.image(family)
    return unless ImageFamilies[family]&.enabled?

    promoted = Image.offered(family)
    return { label: promoted.version, ovf_path: promoted.ova_path, built_at: promoted.built_at } if promoted
    return unless family == ImageFamilies::DEFAULT_IMAGE

    configured = Rails.configuration.x.console[:default_image].to_h.symbolize_keys
    { label: configured[:label], ovf_path: configured[:ovf_path], built_at: nil } if configured[:ovf_path].to_s.match?(Generated::InstanceFile::IMAGE)
  end

  # Whether a VM of any family can be made.
  def self.image_set? = ImageFamilies.enabled.any? { family_refusal(_1.key).nil? }

  # Why a VM of the family can't be requested, or nil.
  def self.family_refusal(key)
    family = ImageFamilies[key] or return "#{key} isn't an operating system here."

    family.closed || ("#{family.label} has no image yet." unless image(key))
  end

  # Its image, or nil.
  def image = (@image ||= self.class.image(family))

  # The Services step's fields: selected ({ role => "1" }), inputs ({ role => { input => text } }) and backups (method,
  # interval, at, zone), as ServicesRequest takes them.
  def services=(form)
    form = form.to_h.stringify_keys
    @service_selected = form["selected"].to_h.select { |_, on| on.to_s == "1" }.keys.map(&:to_s)
    @service_inputs = form["inputs"].to_h
    backups = form["backups"].to_h.stringify_keys
    # The step's one select says the method and, for pg_dump, how often ("pg_dump:weekly").
    @backup_choice = backups.delete("choice")
    method, interval = @backup_choice.to_s.split(":", 2)
    @service_backups = backups.slice(*ServicesRequest::BACKUP_DEFAULTS.keys, "zone").merge({ "method" => method.presence, "interval" => interval.presence }.compact)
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

  # Why the step doesn't offer entry for the VM's image family, or nil (ADR 0020).
  def gated(entry) = entry.family_refusal(family.presence)

  # The services ticked, which Ansible installs, where the family allows them.
  def chosen = ticked.reject { gated(_1) }.map(&:name)

  # Those ticked that it doesn't: chosen for another system, and gone with it once Services is saved.
  def dropped = ticked.select { gated(_1) }

  # The dependencies the services ticked add: { role => the titles of the services that need it }.
  def locked
    chosen.each_with_object({}) do |name, found|
      ServicesRequest.dependencies(catalog, [ name ]).each { (found[_1] ||= []) << catalog.fetch(name).title unless chosen.include?(_1) }
    end
  end

  def picked?(name) = chosen.include?(name) || locked.key?(name)

  # Every service the request installs, what those ticked need first: their catalog names.
  def service_names = chosen.empty? ? [] : ServicesRequest.dependencies(catalog, chosen) | chosen

  # The backup choice as the step shows it: pg_dump weekly at 03:00 unless chosen otherwise.
  def backups = ServicesRequest::BACKUP_DEFAULTS.merge(@service_backups.to_h.compact_blank)

  # PostgreSQL's backups, as its card's select has them.
  BACKUP_CHOICES = { "pg_dump:weekly" => "Weekly", "pg_dump:daily" => "Daily", "pg_dump:monthly" => "Monthly", "pgbackrest" => "Continuous (pgBackRest)", "none" => "None" }.freeze

  def backup_choice = BACKUP_CHOICES.key?(@backup_choice) ? @backup_choice : "pg_dump:weekly"

  # An input's value as typed, for the step's fields.
  def typed(service, input) = @service_inputs.to_h.dig(service, input)

  attr_reader :made_password # the one submit! made (MadePassword), for this request's answer alone

  # Whether PostgreSQL's password is to be made (MADE-PASSWORD), in place of naming a saved one.
  def makes_password? = service_names.include?(MadePassword::ROLE) && typed(MadePassword::ROLE, MadePassword::INPUT) == MadePassword::MAKE

  # Whether apps on other instances are to use its PostgreSQL too (POSTGRES-LISTEN): as chosen, or before that as its rail has it.
  def uses_others? = service_names.include?(PostgresUse::ROLE) && others_chosen? && use_offered?

  def others_chosen? = (PostgresUse.typed(@service_inputs) || PostgresUse.default(tenant_record, rail_record).to_s) == PostgresUse::OTHERS

  def use_offered? = tenant_record.present? && !tenant_record.legacy? && rail_record.present?

  # What choosing them opens, for its card.
  def use_opens = PostgresUse.opens(tenant: tenant_record, front: RailOpenings.new(tenant_record).front_of(rail_record), name: name.presence || "the instance")

  # { role => inputs } for the services file: the services ticked with what they need, and PostgreSQL's backups. A password to make has
  # the name it would get, until submit! has made it.
  def services
    return {} if chosen.empty?

    found = service_names.index_with { |name| ServicesRequest.parse_inputs(catalog, name, @service_inputs).except(*catalog.fetch(name).placements.keys).merge(placed_inputs(name)) }
    found[PostgresUse::ROLE] = found[PostgresUse::ROLE].merge(PostgresUse::INPUT => PostgresUse::OTHERS) if uses_others?
    found = MadePassword.named(found, made_password&.secret_name || (@next_password_name ||= MadePassword.next_name(found))) if makes_password?
    agent = found[ServiceCatalog::FLEET_AGENT]
    found[ServiceCatalog::FLEET_AGENT] = agent.merge("version" => agent_releases.latest) if agent && agent["version"].blank? && agent_releases.latest
    found.keys.each do |name|
      next unless catalog.parts_of(name).map(&:name).include?(ServicesRequest::BACKUP_ROLE)

      backup = ServicesRequest.backup_inputs(backups, found[name])
      found[ServicesRequest::BACKUP_ROLE] = backup if backup
    end
    found
  end

  # Its rules' files, and what they are: what its services must reach, and who reaches its PostgreSQL.
  def change_rules
    parts = reach.change_parts
    uses_others? ? PostgresUse.asked_parts(tenant: tenant_record, rail: rail_record, name:, host: hostname, parts:) : parts
  end

  # What its services must reach out of its tenant (SERVICE-REACH), and what every service of the step may. A destination that the
  # step didn't show, as the tenant was changed since, counts as one it needs: Review shows them all.
  def reach
    @reach ||= begin
      cards = service_cards.reject { gated(_1) }.map(&:name)
      parts = cards.flat_map { |name| catalog.parts_of(name).map(&:name) }
      ServiceReach.new(tenant: Tenants::Roots.tenants.include?(tenant) ? tenant_record : nil, rail: rail_record, family: family.presence, catalog:, services:, candidates: cards + parts, form: reach_form, unseen: :ticked)
    end
  end

  # The fleet agent releases the step offers, the latest first (Integrations::FleetReleases, owner 2026-12-17), read once;
  # none, saying why, while Fleet Security isn't set up.
  def agent_releases = (@agent_releases ||= Integrations::FleetReleases.for_install(family: family.presence))

  def name = super.to_s.strip.downcase

  # The volumes asked for: the rows but a new one with nothing typed, which asks for nothing.
  def asked_rows = rows.reject { |row| row["volume_id"].nil? && row.values_at("name", "size_gb").all?(&:blank?) }

  def new_rows = asked_rows.reject { _1["volume_id"] }

  def attached_rows = asked_rows.select { _1["volume_id"] }

  # Whether a service's data has more than the system disk to go on.
  def volumes? = asked_rows.any?

  def row_name(row) = row["name"].to_s.strip

  def row_gb(row) = row["volume_id"] ? volume_of(row)&.declared_gb : row["size_gb"].to_s.strip.presence

  # An attached row's volume, whatever it is now, or nil when it's no more.
  def volume_of(row) = (@volumes_of ||= Volume.current.where(id: rows.filter_map { _1["volume_id"] }).index_by(&:id))[row["volume_id"]]

  # The unattached volumes it attaches: of the tenant's own root only (owner, 2026-12-20).
  def attached = attached_rows.filter_map { volume_of(_1) }.select { _1.instance_name.nil? && _1.tenant == tenant }.sort_by { [ _1.name, _1.path ] }

  # What the step can still attach: the tenant's unattached volumes, not attached already, whose volumes file no other
  # change has open.
  def attachable
    return [] if tenant.blank?

    found = Volume.unattached.where(tenant:).where.not(volumes_file: nil).where.not(id: attached.map(&:id)).order(:volumes_file, :name).to_a
    open = found.map(&:volumes_file).uniq.select { ChangeRequest.pending_volumes_file(tenant, _1) }
    found.reject { open.include?(_1.volumes_file) }
  end

  # The volumes a retired instance of this name left in this tenant and the request doesn't attach yet. All of them must be:
  # their files are volumes/<name>/ on the datastore, where the new instance's would go.
  def kept_here = Volume.unattached.where(volumes_file: name, tenant:).where.not(id: attached.map(&:id)).order(:name).to_a

  # The disk of a service's placeable path.
  def placed(role, input)
    choice = disks.dig(role, input).to_h
    case choice["on"]
    when "system" then Placed.new(state: :system)
    when "gone" then Placed.new(state: :gone, name: choice["name"].to_s)
    when "row"
      row = asked_rows.find { _1["id"] == choice["row"] }
      row ? Placed.new(state: :row, row:, name: row_name(row)) : Placed.new(state: :gone, name: "") # its name and size were emptied
    else Placed.new(state: :unmade)
    end
  end

  # Whether the step asks for a path's disk: with a volume in the request, or when the volume chosen before is gone.
  def asks_disk?(role, input) = volumes? || placed(role, input).state == :gone

  # Every volume the instance gets, at its SCSI unit, as its file declares it: the new ones, then the attached ones.
  def volume_values
    values = new_rows.map { { "name" => row_name(_1), "size_gb" => _1["size_gb"].to_i, "path" => "volumes/#{name}/#{row_name(_1)}.vmdk", "create_directories" => false } }
    values += attached.map(&:file_values)
    values.zip(Generated::InstanceFile::VOLUME_UNITS).map { |row, unit| row.merge("unit" => unit) }
  end

  # The zones the form offers, or nil when Cloudflare hasn't passed a check (Integrations::Cloudflare.refusal says why).
  def zones = (@zones ||= Integrations::Cloudflare.zones&.map(&:name))

  # The zone the form shows chosen: the one asked for, else the only one offered. With more, none is.
  def chosen_zone = dns_zone.presence || (zones.first if zones&.one?)

  # The zones as the form lists them: [those instances' names are in already, the most used first, and the others].
  def zones_by_use
    used = Instance.current.where.not(dns_name: [ nil, "" ]).pluck(:dns_name).map { _1.split(".", 2).last }.tally
    zones.partition { used.key?(_1) }.then { |here, others| [ here.sort_by { [ -used[_1], _1 ] }, others ] }
  end

  # The VM's full DNS name, or nil until it has both parts.
  def hostname = ("#{name}.#{chosen_zone}" if name.present? && chosen_zone)

  # The chosen domain's wildcard record, which answers for every name in it with no record of its own, as Cloudflare's last
  # check found it, or nil. Only said: the instance's own record comes first.
  def wildcard = ("*.#{chosen_zone}" if Integrations::Cloudflare.zones.to_a.any? { _1.name == chosen_zone && _1.wildcard })

  def capacity = (@capacity ||= Capacity.new)

  def capacity_result
    @capacity_result ||= resources_known? ? capacity.check(**resources) : nil
  end

  # What the size asks for, in one word: a yes past 80% is for that size alone.
  def size_key = resources.values.join("/")

  def accept_warning = accepted_for.present? && accepted_for == size_key

  # Its system disk and the new volumes together, as the Volumes step checks them: one it attaches is counted already. nil
  # without a new one, or while a size isn't known. The size alone past a total is the Instance step's.
  def volumes_result
    @volumes_result ||= disk_result(volumes_key.to_i) if volumes_key && capacity_result&.allowed?
  end

  def volumes_key
    sizes = new_rows.map { _1["size_gb"].to_s.strip }
    (resources[:disk_gb] + sizes.sum(&:to_i)).to_s if resources_known? && sizes.any? && sizes.all? { volume_size?(_1) }
  end

  def accept_volumes = volumes_accepted_for.present? && volumes_accepted_for == volumes_key

  # Its deploy key (InstanceKey), or nil.
  def deploy_key = (given_key if given_key.is_a?(Hash) && given_key["public_key"].present?)

  def deploy_key_fingerprint = deploy_key && Integrations::InstanceAccess.fingerprint(deploy_key["public_key"])

  def no_deploy_key? = given_key == "none"

  # Whether Review has a line for it: not where nothing is deployed to, unless one was made before its services were chosen.
  def deploy_key_line? = deploy_key.present? || InstanceKey.for_services?(services.keys)

  # It has none, and nobody said that it needs none.
  def needs_deploy_key? = tenant_record.present? && deploy_key.nil? && !no_deploy_key? && deploy_key_line?

  # What Review shows, and its fingerprint.
  def review = RequestReview.new(self)

  # Creates the change and starts its first run, the propose run (ChangeRequest.propose!). Returns the change, or nil when
  # the form has errors. draft: the InstanceDraft it came from, which gets the change; one that has it already (Request
  # instance pressed twice) answers with it, asked before the first check, again when that fails, since the first press may
  # just have taken the name, and under the lock. seen: the fingerprint of the Review that was sent; Changed when what
  # would be requested isn't that. deploy_key_seen: the fingerprint of the deploy key it showed, blank for none, by itself since
  # it can be made on that page. code_passed: whether this very request's check of a code passed. Without it no password
  # is made, whatever led here, and nothing is opened.
  def submit!(actor:, draft:, seen:, deploy_key_seen: nil, code_passed: false)
    return draft.change_request if draft.change_request
    return draft.reload.change_request unless valid?
    return refuse_without_code if makes_password? && !code_passed

    RequestLock.hold(self, already: -> { draft.lock!.change_request }) do
      Image.lock_use! # the image read here stays current until the change exists (R114-6)
      raise Changed unless review.fingerprint == seen && draft.request.review.fingerprint == seen
      raise Changed unless deploy_key_seen.nil? || deploy_key_seen == deploy_key_fingerprint.to_s && draft.request.given_key == given_key

      @made_password = MadePassword.make!(services, actor:, host: hostname) if makes_password?
      values = { "name" => name, "network" => Generated::InstanceFile::TENANT, "num_cpus" => resources[:vcpus], "memory_mb" => resources[:memory_gb] * 1024, "disk_gb" => resources[:disk_gb],
                 "guest_id" => ImageFamilies.fetch(family).guest_id, "dns_zone" => chosen_zone, "dns_name" => name, "image_ovf" => image[:ovf_path],
                 "disk_label" => Generated::InstanceFile::CREATED_DISK_LABEL, # created from the image (VM-ONE-SHAPE)
                 "disk_uuid" => true, # disk.EnableUUID from the start, so a first volume needn't power it off (ADR 0017)
                 # A static MAC address of its own, which every rebuild keeps (VOLUME-REBUILD; owner, 2026-12-21).
                 "mac_address" => MacAddress.allocate!(tenant:, name:) }
      values["rail"] = rail_record.posture if rail_record.long_key?
      values["volumes"] = volume_values if volume_values.any?
      files = [ { "write" => values } ]
      files << { "services" => { "name" => name, "services" => services } } if services.any?
      files.concat(left_volumes_files)
      rules, opens = change_rules
      files.concat(rules)
      files << InstanceKey.file(tenant:, name:, key: deploy_key) if deploy_key
      title = "Request #{name} in #{Tenants::Roots.label(tenant)}#{" with #{services.keys.join(', ')}" if services.any?}#{" and volumes #{volume_values.map { _1['name'] }.join(', ')}" if volume_values.any?}"
      ChangeRequest.propose!(root: tenant, title: title.first(120), files:, actor:, reach: opens).tap { draft.update!(change_request: _1) }
    end
  end

  # Why the tenant (a Tenant, or nil) can't take a new VM now, or nil: a VM is made only in a ready new tenant whose root
  # is written, with an address left (ADR 0021 section 1, ADR 0023 points 2 and 4). Its page and the form say it.
  FULL = "is full: it has room for #{Tenants::VM_ADDRESSES} instances.".freeze
  ROOT_NOT_WRITTEN = "has no instance root yet: Write its root, on its page, first.".freeze

  def self.refusal(tenant)
    return "isn't a tenant." unless tenant
    return "is a legacy tenant: it takes no new instances. Request the instance in a new tenant." if tenant.legacy?
    return "isn't ready yet (#{tenant.state.humanize(capitalize: false)}): request the instance once it is." unless tenant.ready?
    return ROOT_NOT_WRITTEN unless tenant.root_written?

    FULL if tenant.full?
  end

  # The same for one of its rails, in place of FULL and "isn't ready yet".
  def self.rail_refusal(tenant, rail)
    return "is being dropped" if rail.dropping?
    return "isn't ready yet" unless rail.ready?
    return "is free again at #{rail.held_until.utc.strftime('%H:%M')} UTC" if rail.held?

    "is full" if tenant.full?(rail)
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

  # Why the tenant asked for isn't one: a request can be begun, or made again, before its tenant is deleted.
  def unknown_tenant
    return "is required" if tenant.blank?

    Tenants::Roots::KEY.match?(tenant) ? "#{Tenants::Roots.label(tenant)} was deleted. Choose another tenant" : "isn't a tenant"
  end

  # The tenant the VM is made in.
  def tenant_record = (@tenant_record ||= Tenant.by_key(tenant))

  # The rail it goes on, or nil while none of several is chosen.
  def rail_record = tenant_record&.then { |tenant| tenant.several_rails? ? tenant.all_rails.find { _1.posture == rail } : tenant.rail }

  # The rails there are to choose from, each with why it can't be, or nil: only for a tenant with several. Protected is chosen at
  # first when it can be.
  def rail_choices = tenant_record&.several_rails? ? tenant_record.all_rails.map { [ _1, self.class.rail_refusal(tenant_record, _1) ] } : []

  def default_rail
    free = rail_choices.filter_map { |rail, why| rail.posture unless why }
    free.find { _1 == "protected" } || free.first
  end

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

  def refuse_without_code
    errors.add(:base, MadePassword::NO_CODE)
    nil
  end

  def ticked
    return [] unless catalog

    Array(@service_selected).filter_map { catalog.entries[_1] }.select { |entry| entry.card? && entry.ansible? && !entry.tunnel? && !entry.runner? }
  end

  def checking?(step) = @checking.nil? || @checking.include?(step)

  # A service's placeable paths on a volume, by its name, for the services file: one on the system disk is left out.
  def placed_inputs(role) = catalog.fetch(role).placements.keys.index_with { placed(role, _1) }.select { |_, on| on.state == :row }.transform_values(&:name)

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
    @image = nil
    @name_holder = nil
    @zones = nil
    @volumes_of = nil
    @volumes_result = nil
    @reach = nil
    @next_password_name = nil
  end

  # The Volumes step, checked as Add and Attach are on Disks (VolumeRequest): names of 1 to 12 characters, none twice,
  # sizes from 1 to 65,536 GB, a free SCSI unit each, no new file whose path is a volume in any root (the datastore is
  # shared), and attached volumes of the tenant's own root, unattached, with their sizes known and no other change of
  # their volumes file open. Each problem is on its row.
  def volumes_fit
    errors.add(:volumes, "An instance takes #{MAX_VOLUMES} volumes at most. Remove #{asked_rows.size - MAX_VOLUMES}") if asked_rows.size > MAX_VOLUMES
    new_rows.each { new_row_fits(_1) }
    attached_rows.each { |row| attached_problem(row, volume_of(row))&.then { |message, fix| errors.add(:volumes, message, row: row["id"], fix:) } }
    asked_rows.group_by { row_name(_1) }.each do |name, same|
      same.drop(1).each { |row| errors.add(:volumes, "#{name} is used twice. Choose another name", row: row["id"], field: "name") } if name.present?
    end
  end

  def volume_size?(typed) = typed.match?(/\A\d{1,5}\z/) && VOLUME_SIZES.cover?(typed.to_i)

  def new_row_fits(row)
    on = { row: row["id"] }
    name_ok = Generated::InstanceFile::VOLUME_NAME.match?(row_name(row))
    errors.add(:volumes, "Use 1 to 12 lowercase letters, digits and hyphens, starting with a letter", field: "name", **on) unless name_ok
    size = row["size_gb"].to_s.strip
    errors.add(:volumes, "Type a size from 1 to 65,536 GB", field: "size_gb", **on) unless volume_size?(size)
    return unless name_ok && Generated::InstanceFile::NAME.match?(name) && Volume.current.exists?(path: "volumes/#{name}/#{row_name(row)}.vmdk")

    errors.add(:volumes, "A volume #{row_name(row)} of #{name} is there already. Choose another name", field: "name", **on)
  end

  # Why a volume can't be attached, and what to open about it, or nil.
  def attached_problem(row, volume)
    return "#{row_name(row)} isn't there any more. Remove it to go on" if volume.nil?
    return "#{volume.name} is on #{volume.instance_name} now. Remove it to go on" if volume.instance_name
    return "#{volume.name} belongs to tenant #{volume.tenant_label}. Remove it to go on" unless volume.tenant == tenant
    return "#{volume.name}'s size isn't known yet. Refresh on Instances, or remove it" unless volume.declared_gb && volume.volumes_file.present?

    open = ChangeRequest.pending_volumes_file(volume.tenant, volume.volumes_file)
    [ "Change ##{open.id} is changing #{volume.name}. Finish it first, or remove it", open ] if open
  end

  # A name a retired instance's volumes are kept under is taken only with all of them (VOLUME-DISKS), so a new instance
  # never takes them back unasked, and nothing is left behind where its own would go. The Volumes step offers them.
  def kept_volumes_are_taken
    kept = kept_here
    errors.add(:volumes, "#{name} had volumes before. Attach them, or choose another name", kept: kept.map(&:name)) if kept.any?
  end

  def rail_chosen
    return if errors.include?(:tenant) || rail_choices.empty?
    return errors.add(:rail, "is required") unless rail_record

    why = self.class.rail_refusal(tenant_record, rail_record)
    errors.add(:rail, "#{rail_record.label} #{why}") if why
  end

  # Review asks for it before it can be sent: the browser downloads the private half there, once.
  def deploy_key_ready = needs_deploy_key? && errors.add(:deploy_key, "Download the deploy key first")

  def tenant_has_room
    return unless Tenants::Roots.tenants.include?(tenant)

    reason = self.class.refusal(tenant_record)
    errors.add(:tenant, "#{Tenants::Roots.label(tenant)} #{reason}") if reason
  end

  def name_is_free
    return errors.add(:name, "must be 2 to 63 lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen") unless Generated::InstanceFile::NAME.match?(name)
    return errors.add(:name, "is reserved") if [ *Generated::InstanceFile::RESERVED, *HostnameUse::SPECIAL ].include?(name)

    @name_holder = self.class.name_holder(name)
    case @name_holder
    when Instance then return errors.add(:name, :taken, message: "#{name} is already an instance in tenant #{@name_holder.tenant_label}", fix: @name_holder)
    when ChangeRequest
      how = @name_holder.kind == "rename" ? "part of a rename" : "requested"
      return errors.add(:name, :taken, message: "#{name} is already #{how} in tenant #{Tenants::Roots.label(@name_holder.root)} (change ##{@name_holder.id})", fix: @name_holder)
    end

    return errors.add(:name, :taken, message: "#{hostname} is a domain of its own. Choose another name") if hostname && HostnameUse.domain?(hostname)

    # Its DNS name: another instance's, one a rename still holds (INSTANCE-RENAME), or a public hostname.
    use = HostnameUse.of_instance(hostname) || HostnameUse.published(hostname) if hostname
    return errors.add(:name, :taken, message: "#{use.words}. Choose another name", fix: use.fix) if use

    # Volumes a retired instance of the name left in another tenant, which this one can't attach (VOLUME-DISKS). Those in
    # this tenant are the Volumes step's (kept_volumes_are_taken), so with no tenant chosen yet it can't be told.
    kept = Volume.unattached.where(volumes_file: name).where.not(tenant:).order(:tenant, :name).first if tenant.present?
    return errors.add(:name, "#{name}'s volumes are still kept in tenant #{Tenants::Roots.label(kept.tenant)}: delete them, or choose another name") if kept

    # A renamed instance keeps backing up to the folder of its first name (INSTANCE-RENAME, ADR 0018): a new one's backups
    # would go there too.
    if (other = InstanceService.backing_up_to(name).first)
      errors.add(:name, "#{name} is where #{other.name}'s backups are kept in the bucket: choose another name")
    end
  end

  # One of the zones Cloudflare's last passing check reached: the module looks it up by name, which that check proved.
  def dns_zone_is_offered
    return errors.add(:dns_zone, Integrations::Cloudflare.refusal, fix: :cloudflare) unless zones
    return errors.add(:dns_zone, "Choose a domain") if chosen_zone.nil?

    errors.add(:dns_zone, "#{chosen_zone} isn't a domain the Cloudflare token reached at its last check: choose another") unless zones.include?(chosen_zone)
  end

  # The console puts its own key on the instance (Runs::ConsoleKey): without one it could never sign in.
  def console_can_sign_in
    why = Integrations::InstanceAccess.refusal and errors.add(:access, why, fix: :vm_access)
  end

  # The services chosen fit the catalog, each path's disk is chosen, their secrets are set, and the worker can reach the VM
  # to install them. Each problem is on its service's card, and its field when it has one.
  def services_fit
    return if Array(@service_selected).empty?
    return errors.add(:services, "No services can be chosen until a plan has recorded them. Refresh on Instances") if catalog.nil?
    return if chosen.empty?
    return errors.add(:services, "Services can't be installed until Instance access is set up", fix: :vm_access) unless Integration.for("vm_access").set_up?

    given = services
    service_names.each do |role|
      inputs_fit(role, given.fetch(role))
      disks_fit(role)
      secrets_fit(role, given.fetch(role))
    end
    backups_fit(given) if given.key?(ServicesRequest::BACKUP_ROLE)
    agent_fits(given.fetch(ServiceCatalog::FLEET_AGENT)) if given.key?(ServiceCatalog::FLEET_AGENT)
    reach_fits
  end

  # Its rules, by the checks of the tenant's own page. Another change of them is waited for (FR-6.5: a file has one open change).
  def reach_fits
    busy = reach.busy
    return errors.add(:services, busy.words || "#{busy.tenant.name}'s rules are in another change that isn't done yet", fix: busy.change) if busy

    return service_problem(PostgresUse::ROLE, "PostgreSQL's superuser can't connect from other instances: choose another application user", input: "app_user") if uses_others? && services.dig(PostgresUse::ROLE, "app_user") == "postgres"

    change_rules
  rescue ArgumentError => e
    errors.add(:services, e.message.upcase_first)
  end

  def service_problem(role, message, **where) = errors.add(:services, message, service: role, **where)

  def inputs_fit(role, inputs)
    pasted = not_names.filter_map { |field| field.delete_prefix("#{role}.") if field.start_with?("#{role}.") }
    pasted.each { service_problem(role, "Type the secret's name, not its value", input: _1) }
    # A volume's own name is the Volumes step's to check.
    catalog.check_inputs(role, inputs.except(*catalog.fetch(role).placements.keys)) if pasted.empty?
    hostnames_fit(role, inputs)
  rescue ServiceCatalog::Invalid => e
    input, words = input_problem(role, e.message)
    service_problem(role, words, input:)
  end

  # What a service is opened at can't be an instance's DNS name, this one's either.
  def hostnames_fit(role, inputs)
    HostnameUse.published_in(role => inputs).each do |taken|
      input = inputs.key(taken)
      next service_problem(role, "#{taken} is this instance's own hostname. Choose another here, or another name for it", input:) if taken == hostname

      use = HostnameUse.of_instance(taken) and service_problem(role, "#{use.words}. Choose another", input:, fix: use.fix)
    end
  end

  # The catalog's refusal of an input, as the card says it: [input, words].
  def input_problem(role, message)
    input, partner = message.scan(/#{role}\.(\w+)/).flatten
    labels = [ input, partner ].compact.map { catalog.fetch(role).inputs.dig(_1, "label") }
    [ input, if partner then "Set #{labels.to_sentence} together" elsif message.end_with?("is required") then "#{labels.first} is required" else "#{labels.first} isn't valid" end ]
  end

  def disks_fit(role)
    entry = catalog.fetch(role)
    entry.placements.each_key do |input|
      on = placed(role, input)
      if on.state == :gone then service_problem(role, "#{on.name.present? ? "Volume #{on.name}" : 'Its volume'} was removed. Choose again", input:)
      elsif on.state == :unmade && volumes? then service_problem(role, "Choose where #{entry.title} keeps its #{self.class.kept_words(role)}", input:)
      end
    end
  end

  # What a service keeps on its disk, in a word: Docker's are files of all kinds, its containers' too.
  def self.kept_words(role) = role == "docker" ? "files" : "data"

  def secrets_fit(role, inputs)
    inputs.each do |input, value|
      next if makes_password? && MadePassword.input?(role, input)
      next unless value.is_a?(Hash) && ServiceCatalog::ENV_NAME.match?(value["secret"].to_s)

      problem = ServicesRequest.secret_problem(role => { input => value }) or next
      reserved = Runs::AnsibleWork::RESERVED_ENV.match?(value["secret"])
      service_problem(role, reserved ? problem : "#{value['secret']} isn't set", input:, fix: (:service_secrets unless reserved))
    end
  end

  # PostgreSQL's backups, on its card: after its own problems, which they follow from (its databases).
  def backups_fit(given)
    role = catalog.fetch(ServicesRequest::BACKUP_ROLE).part_of
    return service_problem(role, "Backups need the Backup bucket", input: "backups", fix: :backup_bucket) unless Integration.for("backup_bucket").set_up?
    return service_problem(role, "Choose how often to back up", input: "backups") unless @backup_choice.blank? || BACKUP_CHOICES.key?(@backup_choice)
    return if errors.any? { _1.options[:service] == role }

    catalog.check_inputs(ServicesRequest::BACKUP_ROLE, given.fetch(ServicesRequest::BACKUP_ROLE))
  rescue ServiceCatalog::Invalid
    service_problem(role, "Type the backups' time as HH:MM", input: "backups")
  end

  # The worker gets the agent's token from Fleet Security when it installs it (FLEET-AGENT-SERVICE, ADR 0015).
  def agent_fits(inputs)
    return service_problem(ServiceCatalog::FLEET_AGENT, "The fleet agent needs Fleet Security", fix: :fleet_cmdb) unless Integrations::FleetCmdb.ready?

    problem = ServicesRequest.release_refusal(agent_releases, inputs["version"])
    service_problem(ServiceCatalog::FLEET_AGENT, problem, input: "version") if problem
  end

  def image_is_set
    errors.add(:image, "No image is set up to make an instance from", fix: :images) unless self.class.image_set?
  end

  def family_is_offered
    return if errors.include?(:image)

    refusal = self.class.family_refusal(family) if family.present?
    errors.add(:family, refusal ? "#{refusal} Choose another" : "Choose an operating system") if family.blank? || refusal
  end

  def fits_capacity
    case capacity_result&.status
    when :unset then errors.add(:capacity, "The host's totals aren't set", fix: :sizes)
    when :refused then capacity_result.short.each { errors.add(:capacity, _1) }
    when :warn then errors.add(:accept_warning, capacity_result.short.join(" ")) unless accept_warning
    end
  end

  def fits_with_volumes
    case volumes_result&.status
    when :refused then volumes_result.short.each { errors.add(:volumes, _1) }
    when :warn then errors.add(:accept_volumes, volumes_result.short.join(" ")) unless accept_volumes
    end
  end

  # A catalog size's disk.
  def default_disk_gb(type) = type&.disk_gb
end
