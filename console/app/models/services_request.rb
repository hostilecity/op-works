# Change an instance's services (P4-INSTALL, FR-4.2, FR-4.3; mockup services.html): which catalog services it has and
# their inputs, checked against the catalog as the worker last recorded it from main, and proposed as a change that
# writes its instance_<name>.services.yml. Ansible checks it before approval and applies it after the merge. A secret
# input names an environment variable (Settings, Service secrets), never a value. Removing a service from the file stops
# the console managing it; Ansible doesn't uninstall it (each entry's uninstall says what to do by hand).
#
# The fleet agent (FLEET-AGENT-SERVICE) is a service like the others, with two differences: it is added only where its
# image family has an agent release and Fleet Security is set up, and taking it out really uninstalls it (the catalog's
# removes: uninstall), which the change records, so its apply plays the uninstall and retires the host in Fleet Security.
# Its install chooses the release (its version input), the latest Fleet Security serves unless another is picked, and is
# refused while Fleet Security's releases can't be read (owner, 2026-12-17). It has no settings to edit afterwards:
# Fleet Security's rollouts upgrade and roll back an enrolled agent.
#
# Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE) has its tunnel and routes' DNS records in a generated Terraform file
# beside the services file (Generated::TunnelFile): its install writes both (the tunnel, no routes), a change of its
# routes' hostnames writes both (TunnelRoute), and its Remove, refused while it has routes, deletes the tunnel file. Its
# settings aren't edited here: its routes are on its Tunnel tab, and its name is the tunnel's in Cloudflare.
#
# The GitHub runner (RUNNER-REGISTRATION-SCOPE) registers to one target, an organization or one repository, chosen from
# what the GitHub App integration's last passing test found; its install fills in its user (runner unless another is
# typed), which no edit changes (fixed after install). A change that installs, changes or removes it says so
# (runner_change), so only its apply mints the runners' tokens, and records the inputs main had (runner_before), so the
# removal tokens are for the target being replaced, taken from the last applied services file, never the VM.
#
# The marketplace (SERVICES-MARKETPLACE; mockups services-v3-*.html) changes one service at a time: install adds it with
# the dependencies main hasn't got (and, for PostgreSQL, its backups, which are part of it), edit replaces its inputs,
# and remove takes it out with the roles that are part of it, refused while another service needs it. Each is still one
# change of the whole file, as above.
class ServicesRequest
  include ActiveModel::Model

  OPERATIONS = %w[install edit remove].freeze
  # Backups when PostgreSQL is installed (owner, 2026-12-16): pg_dump weekly at 03:00 unless the dialog says otherwise.
  BACKUP_DEFAULTS = { "method" => "pg_dump", "interval" => "weekly", "at" => "03:00" }.freeze
  BACKUP_ROLE = "backup_agent".freeze

  attr_reader :instance, :services, :operation, :service, :backups
  attr_reader :made_password # the one submit! made (MadePassword), for this request's answer alone
  attr_accessor :takes_back # whether it takes PostgreSQL back from other instances (PostgresUse), and so may end a change that let them
  attr_writer :online # what else puts an app online in this change (OnlineRequest), or nil
  attr_accessor :reach_form # what was ticked of what the tenant can't reach yet (ServiceReach)

  validate :changeable
  validate :runner_repository_chosen, if: -> { errors.none? && service == ServiceCatalog::RUNNER && operation != "remove" }, prepend: true
  validate :fixed_kept, if: -> { errors.none? && @fixed_changed }, prepend: true
  validate :services_fit_catalog, if: -> { errors.none? }
  validate :on_its_system, if: -> { errors.none? }
  validate :console_database_kept, if: -> { errors.none? }
  validate :public_hostnames_free, if: -> { errors.none? }
  validate :secrets_named_well, if: -> { errors.none? }
  validate :placements_fit, if: -> { errors.none? }
  validate :volumes_kept # beside the open change refusing every services change of the instance (vm_change), said for itself
  validate :something_changes, if: -> { errors.none? }
  validate :operation_fits, if: -> { operation }, prepend: true
  validate :reach_fits, if: -> { errors.none? && (operation == "install" || online) }
  validate :use_fits, if: -> { errors.none? && uses_others? }
  validate :backups_possible, if: -> { errors.none? && operation == "install" }
  validate :agent_possible, if: -> { errors.none? && services.key?(ServiceCatalog::FLEET_AGENT) && !current.key?(ServiceCatalog::FLEET_AGENT) }
  validate :tunnel_possible, if: -> { errors.none? && (services.key?(ServiceCatalog::TUNNEL) || current.key?(ServiceCatalog::TUNNEL)) }
  validate :runner_possible, if: -> { errors.none? && services.key?(ServiceCatalog::RUNNER) && services[ServiceCatalog::RUNNER] != current[ServiceCatalog::RUNNER] }

  # selected: { role => "1" } for the services to have. inputs: { role => { input => text } } as typed, a list's items
  # separated by commas or spaces.
  def initialize(instance:, selected: nil, inputs: nil, services: nil)
    @instance = instance
    @selected = selected
    @inputs = inputs
    @services = services || (selected.nil? ? current : parse)
  end

  # Install service with its typed inputs, the dependencies main hasn't got, and its backups (method, interval, at) when
  # it has a backup role as a part. A dependency's own inputs are typed in the same dialog.
  # reach: what was ticked of what its tenant can't reach yet, whose rules are in the same change (SERVICE-REACH).
  def self.install(instance:, service:, inputs: nil, backups: nil, reach: nil) = operate(instance, "install", service, inputs, backups).tap { _1.reach_form = reach }

  # The same install with routes, which its dialog has none of.
  def routing(routes) = tap { @services = services.merge(ServiceCatalog::TUNNEL => services[ServiceCatalog::TUNNEL].merge("routes" => routes)) }

  # Replace service's inputs with the ones typed: an input left empty is taken out.
  def self.edit(instance:, service:, inputs: nil) = operate(instance, "edit", service, inputs, nil)

  # Take service out of the file, with every role that is part of it.
  def self.remove(instance:, service:) = operate(instance, "remove", service, nil, nil)

  def self.operate(instance, operation, service, inputs, backups)
    new(instance:, inputs:, services: {}).tap { _1.send(:operate, operation, service.to_s, backups) }
  end
  private_class_method :operate

  # The catalog entry the operation is for, or nil when the catalog has no card of that name Ansible installs.
  def entry
    found = catalog&.entries&.dig(service)
    found if found&.card? && found.ansible?
  end

  # Installed services that need service (beside the roles that are part of it), which refuse its removal.
  def dependents
    return [] unless catalog && service

    parts = catalog.parts_of(service).map(&:name)
    (current.keys - parts - [ service ]).filter_map { catalog.entries[_1] }.select { _1.card? && _1.depends_on.include?(service) }
  end

  # The dependencies an install adds: those main hasn't got, each before what needs it.
  def added_dependencies = operation == "install" && entry ? self.class.dependencies(catalog, [ service ]) - current.keys : []

  # The roles the catalog says need name first, recursively, in the order they're installed: [role names].
  def self.dependencies(catalog, names, seen = [])
    names.each do |name|
      catalog.fetch(name).depends_on.each do |dependency|
        next if seen.include?(dependency)

        dependencies(catalog, [ dependency ], seen)
        seen << dependency unless seen.include?(dependency)
      end
    end
    seen - names
  end

  # The backup role's inputs for a PostgreSQL with app_databases, or nil for none: Solid Queue, Cache and Cable's
  # databases are left out, as BackupPolicy does (FR-5.1), unless they are all it has.
  def self.backup_inputs(backups, postgres)
    choice = BACKUP_DEFAULTS.merge(backups.to_h.transform_keys(&:to_s).compact_blank)
    return nil if choice["method"] == "none"

    databases = Array(postgres.to_h["app_databases"])
    inputs = { "method" => choice["method"], "databases" => databases.grep_v(BackupPolicy::SOLID).presence || databases, "at" => choice["at"].to_s.strip }
    inputs["interval"] = choice["interval"] if choice["method"] == "pg_dump"
    inputs.merge(BackupSchedule.zone_input(choice["zone"]))
  end

  # Why the services' secret inputs can't be used, or nil: one the worker's own settings use, or one that isn't set.
  def self.secret_problem(services)
    names = services.values.flat_map { |inputs| inputs.to_h.values.filter_map { _1["secret"] if _1.is_a?(Hash) } }.uniq
    reserved = names.grep(Runs::AnsibleWork::RESERVED_ENV)
    return "#{reserved.join(', ')} can't be a service secret's name: Ansible, ssh, git or Python reads it" if reserved.any?

    missing = names - ServiceSecret.where(name: names).pluck(:name)
    "#{missing.join(', ')} #{missing.one? ? "isn't" : "aren't"} set in Settings, Service secrets: set #{missing.one? ? 'it' : 'them'} first" if missing.any?
  end

  # The network Kamal puts the app's containers on: its own name for it, which no setting changes.
  KAMAL_NETWORK = "kamal".freeze

  # Why the console's own instance can't have these services, or nil: what applying them would do to the PostgreSQL
  # container, whose database the worker applying them uses. By the services themselves, not by what they change: main may
  # have what was never applied, so it doesn't say what the server runs.
  # - With pgBackRest, Ansible recreates the container on an image of its own.
  # - With pg_dump it recreates it only where pgBackRest ran before, which any sign of it counts as.
  # - Off Kamal's network, it recreates it where the console can't reach it.
  # No backups leave the container alone.
  #
  # before: main's services, where they are known. The worker never applies Docker or PostgreSQL there
  # (Runs::AnsibleWork#playbook), so adding, changing or removing either would be approved and do nothing.
  def self.console_refusal(tenant, name, services, before: nil)
    return unless MoveRequest.console_named?(tenant, name)

    method = services[BACKUP_ROLE].to_h["method"]
    postgres = services["postgres"]
    what = if method == "pgbackrest" then "pgBackRest would restart the database it uses."
    elsif method && pgbackrest_ran?(name) then "it may still have pgBackRest, and leaving that would restart the database it uses."
    elsif postgres && postgres["kamal_network"] != KAMAL_NETWORK then "its PostgreSQL stays on the #{KAMAL_NETWORK} network, where the console reaches it."
    elsif before && Runs::AnsibleWork::KEPT_ON_CONSOLE.any? { [ before.key?(_1), before[_1].to_h ] != [ services.key?(_1), services[_1].to_h ] } then "change its Docker and PostgreSQL by hand."
    end
    "#{name} runs this console: #{what}" if what
  end

  # Whether an instance of this name, in any tenant (a move keeps the server), has or had pgBackRest: on main, in a change
  # that reached main, or found by a check of its backups.
  def self.pgbackrest_ran?(name)
    pgbackrest = { BACKUP_ROLE => { method: "pgbackrest" } }
    InstanceService.where(name:).where("services @> ?", pgbackrest.to_json).exists? || BackupCheck.where(name:, backup_method: "pgbackrest").exists? ||
      ChangeRequest.where.not(merge_sha: nil).where("files @> ?", [ { services: { name:, services: pgbackrest } } ].to_json).exists?
  end
  private_class_method :pgbackrest_ran?

  # What the services an install adds must reach out of its tenant (SERVICE-REACH). The parts it could have count for what the dialog
  # can show, such as backups before their method is chosen.
  def reach
    return @reach if @reach
    return @reach = online.reach_for(self) if online

    added = operation == "install" && entry ? added_dependencies + [ service ] + catalog.parts_of(service).map(&:name) : []
    @reach = ServiceReach.new(tenant: (tenant = Tenant.by_key(instance.tenant)), rail: tenant&.rail_of(instance), family: instance.family, catalog:, services: services.slice(*(added - current.keys)), candidates: added - current.keys, form: reach_form)
  end

  # Those its install adds, whatever else its dialog says: ServiceReach's services, and the parts that are chosen there.
  def reach_roles = added_dependencies + [ service ]

  # A change's title for the operation, or nil for a change of the whole file.
  def operation_title
    return nil unless operation && entry

    { "install" => "Install #{entry.title} on", "edit" => "Change #{entry.title}'s settings on", "remove" => "Remove #{entry.title} from" }
      .fetch(operation) + " #{instance.name} in #{instance.tenant_label}"
  end

  def catalog
    return @catalog if defined?(@catalog)

    @catalog = begin
      StoredCatalog.catalog
    rescue ServiceCatalog::Invalid
      nil
    end
  end

  def recorded
    return @recorded if defined?(@recorded)

    @recorded = InstanceService.for(instance)
  end

  # What main has now: the services file the worker last recorded. Or, while a route's takeover
  # hasn't finished, as the last change merged since wrote it: that takeover, or one after it, such as a move of its data
  # (MOUNT-MOVE). No plan of its root records it once the DNS record the takeover imports is gone (TUNNEL-ROUTE-TAKEOVER).
  def current
    return {} unless recorded&.state == "generated"
    return @current if defined?(@current)

    unrecorded = ChangeRequest.unfinished_takeovers([ instance.tenant ]).any? { _1.instance_name == instance.name } || (open_change&.use && open_change.merged?)
    last = ChangeRequest.where(kind: "services", merged_at: recorded.synced_at..).merged_newest_first.find_by(target_path: Generated::ServicesFile.path_for(instance.tenant, instance.name)) if unrecorded
    @current = last ? last.files.first.dig("services", "services") : recorded.services
  end

  # The catalog's services Ansible installs, which the form offers.
  def offered = catalog ? catalog.entries.values.select(&:ansible?) : []

  # An input's value as the form shows it.
  def shown(service, input)
    value = services.dig(service, input)
    case value
    when Array then value.join(", ")
    when Hash then value["secret"]
    else value
    end
  end

  # Why the services can't be changed here at all, or nil. Shown in place of the form.
  def refusal
    return "Services can be changed once a plan has recorded the catalog from main: Refresh on Instances." if catalog.nil?
    return "#{instance.name} isn't in git and created: change its services once main is applied." unless instance.in_git && instance.in_state
    return "#{recorded.path} isn't the console's, or was edited by hand: convert it in a pull request first." if recorded&.state == "edited"
    return "Change ##{pending_change.id} for #{instance.name}'s services is still open." if pending_change
    return "The move of PostgreSQL's data on #{instance.name} isn't finished (change ##{unfinished_move.id}): finish it, or cancel it, first." if unfinished_move
    # Ansible beside a resize's power cycle or a retire would act on a VM that is going away or off (review R152-5).
    return "Change ##{vm_change.id} for #{instance.name} is still open: change its services once it is applied or ended." if vm_change
    return ChangeRequest.hold_refusal([ instance.tenant ]) if ChangeRequest.hold_refusal([ instance.tenant ]) # TENANT-MOVE

    RebuildRequest.hold_refusal(instance) # VOLUME-REBUILD: its backup holds the instance
  end

  def pending_change = (open_change unless replaced_change)

  # The open change whose place this one takes, or nil.
  def replaced_change = stopped_takeover || stopped_use

  # The one that opens PostgreSQL to other instances, merged and stopped: main says that they use it, until this takes it back.
  def stopped_use = (open_change if takes_back && open_change&.use_to_take_back?)

  # The merged change whose routes these services take out again, when its apply stopped before their DNS records moved: this
  # one takes its place, as Plan again can't finish it once a record was deleted or made again in Cloudflare.
  def stopped_takeover
    open_change if open_change&.stopped_takeover? && services.key?(ServiceCatalog::TUNNEL) && !self.class.route_hostnames(services[ServiceCatalog::TUNNEL]).intersect?(open_change.takes_over.keys)
  end

  def open_change
    return @open_change if defined?(@open_change)

    # Or the rename of an instance its tunnel routes to, which writes the file too (INSTANCE-RENAME).
    @open_change = ChangeRequest.pending.find_by(target_path: Generated::ServicesFile.path_for(instance.tenant, instance.name)) || ChangeRequest.pending_services_rename(instance.tenant, instance.name)
  end

  # A move of its data that main has and the instance hasn't (MOUNT-MOVE), or the change that ends it: main may name one
  # disk while the data is on another.
  def unfinished_move = DataMoveHold.unfinished(instance.tenant, instance.name)

  def vm_change
    return @vm_change if defined?(@vm_change)

    @vm_change = ChangeRequest.pending_for(instance) || ChangeRequest.pending_move_of(instance)
  end

  # title: the pull request's, when another form (BackupPolicy) says better what changes. code_passed: whether this very
  # request's check of a code passed. Without it no password is made, whatever led here, and nothing is opened.
  # port: who uses PostgreSQL (PostgresUse), whose port and rules are in the same change.
  def submit!(actor:, title: nil, code_passed: false, port: nil)
    return nil unless valid?
    return refuse_without_code if makes_password? && !code_passed

    RequestLock.hold(self) do
      names = services.keys
      title ||= operation_title
      title ||= names.empty? ? "Remove #{instance.name}'s services in #{instance.tenant_label}" : "Services on #{instance.name} in #{instance.tenant_label}: #{names.join(', ')}"
      make_password!(actor)
      file = { "name" => instance.name, "services" => services, "uninstall" => uninstalls.presence, "runner_before" => runner_before,
               "runner_change" => (true if services[ServiceCatalog::RUNNER] != current[ServiceCatalog::RUNNER]) }.compact
      replaced = replaced_change&.lock!
      if replaced && (replaced.applying? || !(replaced.stopped_takeover? || replaced.use_to_take_back?))
        errors.add(:base, "Change ##{replaced.id} is running again.")
        raise ActiveRecord::Rollback
      end
      replaced&.update!(state: "superseded") if port # its rules' file is this one's to write
      signs = online ? online.sign_in_parts(actor) : []
      rules, opens = port ? port.change_parts : operation == "install" || online ? reach.change_parts : [ [], nil ]
      rules, opens = postgres_use.change_parts([ rules, opens ]) if uses_others?
      opens = opens.merge("takes_back" => replaced.id) if port && replaced
      files = [ { "services" => file }, *tunnel_files, *signs, *rules ]
      replaced&.update!(state: "superseded") # one open change for each file
      ChangeRequest.propose!(root: instance.tenant, title: title.first(120), kind: "services", files:, actor:, reach: opens, online: online&.facts(reach), audit: { "services" => [ current.keys, names ] })
                   .tap { replaced&.superseded!(by: _1, actor:) }
    end
  end

  # Its install lets apps on other instances use PostgreSQL too (POSTGRES-LISTEN).
  def uses_others? = operation == "install" && !current.key?(PostgresUse::ROLE) && PostgresUse.others?(services)

  # Which of the two its install's form has chosen: as it was sent, or before that the rail's own.
  def postgres_use = PostgresUse.new(instance:, to: @inputs.nil? ? PostgresUse.default(tenant_here, tenant_here&.rail_of(instance)) : PostgresUse.typed(@inputs), installing: self)

  # Whether its install makes PostgreSQL's password (MADE-PASSWORD), in place of naming a saved one.
  def makes_password? = @makes_password == true

  # The GitHub runner's inputs on main when this change replaces or removes them, or nil: its apply mints the removal
  # tokens for the target they name.
  def runner_before
    before = current[ServiceCatalog::RUNNER]
    before if before && services[ServiceCatalog::RUNNER] != before
  end

  # The roles this change takes out whose Remove really uninstalls them (the fleet agent).
  def uninstalls = (current.keys - services.keys).select { catalog.entries[_1]&.uninstalls? }

  # Why the fleet agent can't be added to this VM, or nil (FLEET-AGENT-SERVICE): its image family has no agent release
  # (ADR 0020); Fleet Security isn't set up, so the worker couldn't get its token; or the host of its last Remove isn't retired
  # yet, so a reinstall would find it still enrolled.
  def agent_refusal
    entry = catalog&.entries&.dig(ServiceCatalog::FLEET_AGENT) or return nil
    family = entry.family_refusal(instance.family)
    return "#{family}." if family
    return "The fleet agent needs Fleet Security set up in Settings, Integrations." unless Integrations::FleetCmdb.ready?

    # The latest Remove of it whose apply got as far as the uninstall: its retire not started (nil), under way or failed.
    changes = ChangeRequest.through_renames(instance) { |name| Generated::ServicesFile.path_for(instance.tenant, name) }.where(kind: "services", state: %w[applied failed])
    removal = changes.order(id: :desc).find(&:removes_agent?)
    if removal && (removal.applied? || removal.fleet_state) && [ nil, "retiring", "retire_failed", "unchecked" ].include?(removal.fleet_state)
      return "Change ##{removal.id} removed the fleet agent and hasn't retired its host in Fleet Security: retire it there first (its page offers it again)."
    end

    self.class.release_refusal(agent_releases, services.dig(ServiceCatalog::FLEET_AGENT, "version"))
  end

  # The fleet agent releases its install offers (Integrations::FleetReleases), read once.
  def agent_releases = (@agent_releases ||= Integrations::FleetReleases.for_install(family: instance.family))

  # Why the fleet agent can't be installed at version, or nil: Fleet Security's releases can't be read, or it doesn't serve
  # that one for the family (VmRequest's Services step asks the same).
  def self.release_refusal(offer, version)
    return "Fleet Security's agent releases can't be read, so the release to install can't be chosen: #{offer.problem}. Try again." if offer.problem
    return nil if offer.include?(version)

    "Fleet agent #{version.presence || '(none)'} isn't a release Fleet Security offers for this instance: choose one of #{offer.versions.join(', ')}."
  end

  # The tunnel file the change writes or deletes beside the services file (CLOUDFLARE-TUNNEL-SERVICE): the tunnel with no
  # routes for an install, its deletion for a Remove, and the routes' hostnames when they change (main's tunnel values,
  # from the last merged change that wrote the file); none when only a route's target or scheme changes.
  def tunnel_files
    before, after = [ current, services ].map { _1[ServiceCatalog::TUNNEL] }
    return [] if before.nil? && after.nil?
    return [ { "delete" => Generated::TunnelFile.path_for(instance.tenant, instance.name) } ] if after.nil?

    hostnames = self.class.route_hostnames(after)
    return [] if before && hostnames == self.class.route_hostnames(before)

    values = before ? tunnel_on_main : new_tunnel
    # The records taken over before (TUNNEL-ROUTE-TAKEOVER), and those in another zone (TUNNEL-ZONES), stay with their routes; one
    # whose route goes is looked at by the worker, which deletes it only while it points here.
    taken, leaving = values["takeovers"].to_h.partition { |host, _| hostnames.include?(host) }.map(&:to_h)
    had = values["zones"].to_h
    zones = had.merge((hostnames - self.class.route_hostnames(before)).index_with { self.class.other_zone(_1, values["dns_zone"]) }.compact)
    leaving = (had.keys - hostnames).index_with { {} }.merge(leaving)
    [ { "tunnel" => values.except("takeovers", "zones").merge("routes" => hostnames, **{ "takeovers" => taken, "leaving" => leaving, "zones" => zones }.compact_blank) } ]
  end

  # The zone a new route's record goes in, when that isn't the tunnel's own (dns_zone): { "name", "id" }, or nil.
  def self.other_zone(hostname, dns_zone)
    zone = Integrations::Cloudflare.zone_of(hostname)
    { "name" => zone.name, "id" => zone.id } if zone && zone.name != dns_zone
  end

  def self.route_hostnames(inputs) = Array(inputs.to_h["routes"]).map { _1["hostname"] }.sort

  # The tunnel file's values as main has them: the last merged services change of the instance that wrote or deleted it,
  # or its rename, which wrote it under the new name.
  def tunnel_on_main = self.class.tunnel_on_main(instance.tenant, instance.name)

  def self.tunnel_on_main(tenant, name)
    values = tunnel_change_on_main(tenant, name)&.tunnel_values or return
    zones = values["zones"].to_h.slice(*values["routes"]) # but one of a record it let go
    values.except("routes", "install", "taking", "leaving", "settled", "zones", "routes_before").merge({ "zones" => zones }.compact_blank)
  end

  def self.tunnel_change_on_main(tenant, name)
    path = Generated::ServicesFile.path_for(tenant, name)
    renames = ChangeRequest.where(kind: "rename", root: tenant).where("files @> ?", [ { tunnel: { name: } } ].to_json)
    ChangeRequest.where(kind: "services", target_path: path).or(renames).merged_newest_first.find { _1.tunnel? || _1.kind == "rename" }
  end

  # An install's tunnel: in the account and zone the Cloudflare check recorded, the zone the instance's own record is in.
  # install: its plan may create the tunnel and its secret (Runs::TunnelWork), which no later change's may.
  def new_tunnel
    { "name" => instance.name, "tunnel_name" => services.dig(ServiceCatalog::TUNNEL, "tunnel_name"), "account_id" => Integrations::Cloudflare.account_id, "dns_zone" => tunnel_zone,
      "install" => true }
  end

  # The zone of the instance's own record: what its instance file says, else its record's name past the first label.
  def tunnel_zone = instance.file_values.to_h["dns_zone"].presence || instance.dns_name.to_s.split(".", 2).last

  # Forgets the open changes it read, so RequestLock.hold checks again under the lock (also for ServicesMainCheck).
  def reset_checks
    %i[@open_change @vm_change @current @reach].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  # The names of the volumes attached to the instance, as its last plan recorded them: where the install dialog's Storage
  # section can place a path (VOLUME-ROLES).
  def volume_names = (@volume_names ||= Volume.current.where(tenant: instance.tenant, instance_name: instance.name).order(:name).pluck(:name))

  private

  attr_reader :online

  def parse
    chosen = @selected.to_h.select { |_, on| on.to_s == "1" }.keys.map(&:to_s)
    chosen.index_with { |name| self.class.parse_inputs(catalog, name, @inputs).merge(used_by(name)) }
  end

  # One service's inputs as typed ({ role => { input => text } }), by their types in the catalog: a list's items separated
  # by commas or spaces, a secret as the name of one. An empty field is left out.
  def self.parse_inputs(catalog, service, inputs)
    typed = inputs.to_h.fetch(service, {})
    typed = {} unless typed.is_a?(Hash)
    typed = MadePassword.typed(service, typed)
    spec = catalog&.entries&.dig(service)&.inputs || {}
    typed.each_with_object({}) do |(input, text), values|
      if spec.dig(input.to_s, "type") == "runner_target"
        target = runner_target(text)
        values[input.to_s] = target if target.present?
        next
      end

      text = text.to_s.strip
      next if text.empty?

      next if spec.dig(input.to_s, "type") == "routes" # set on the Tunnel tab (TunnelRoute), never typed here
      next if [ service, input.to_s ] == ServiceCatalog::USED_BY # nor that, which opens a port

      values[input.to_s] = case spec.dig(input.to_s, "type")
      when "identifiers", "labels" then text.split(/[\s,]+/).reject(&:empty?)
      when "secret" then { "secret" => text }
      when "count" then text.match?(/\A\d{1,4}\z/) ? text.to_i : text
      else text
      end
    end
  end

  # A runner target as the dialog sends it: { account, scope, repository }, the account's whole organization (scope org)
  # or the repository chosen; or as text. Checked against the catalog, and the GitHub App's last test, later.
  def self.runner_target(form)
    return form.to_s.strip unless form.respond_to?(:to_h) && !form.is_a?(String)

    form = form.to_h.transform_keys(&:to_s)
    form["scope"].to_s == "org" ? "org:#{form['account'].to_s.strip}" : "repo:#{form['repository'].to_s.strip}"
  end
  private_class_method :runner_target

  def operate(operation, service, backups)
    @operation = operation
    @service = service
    @backups = BACKUP_DEFAULTS.merge(backups.to_h.transform_keys(&:to_s).slice(*BACKUP_DEFAULTS.keys, "zone").compact_blank)
    @services = current
    return unless entry

    @services = case operation
    when "install" then install_services
    when "edit" then entry.tunnel? ? current : current.merge(service => keep_fixed(self.class.parse_inputs(catalog, service, @inputs)))
    else current.except(service, *catalog.parts_of(service).map(&:name))
    end
  end

  # Who uses PostgreSQL stays as main has it: no form of its settings says it (ServiceCatalog::USED_BY).
  def used_by(name) = name == ServiceCatalog::USED_BY.first ? current[name].to_h.slice(ServiceCatalog::USED_BY.last) : {}

  # An edit keeps a fixed input as installed (the GitHub runner's user): one typed otherwise is refused.
  def keep_fixed(inputs)
    installed = current[service].to_h
    inputs.merge!(used_by(service))
    entry.fixed_inputs.each do |key|
      if inputs.key?(key) && inputs[key] != installed[key]
        @fixed_changed = entry.inputs.dig(key, "label")
        @fixed_placement = key if entry.placements.key?(key)
      end
      installed.key?(key) ? inputs[key] = installed[key] : inputs.delete(key)
    end
    inputs
  end

  # An install's inputs with each blank one that has a default filled in (the GitHub runner's user).
  def self.with_defaults(entry, inputs)
    entry.inputs.each { |key, spec| inputs[key] = spec["default"] if spec.key?("default") && !inputs.key?(key) }
    inputs
  end

  def tenant_here = Tenant.by_key(instance.tenant)

  def use_fits
    use = postgres_use
    use.validate
    use.errors.each { errors.add(:base, _1.message) }
  end

  def install_services
    added = (added_dependencies + [ service ]).index_with { self.class.with_defaults(catalog.fetch(_1), self.class.parse_inputs(catalog, _1, @inputs)) }
    added[service] = agent_inputs(added[service]) if entry.agent?
    added[PostgresUse::ROLE] = added[PostgresUse::ROLE].merge(PostgresUse::INPUT => PostgresUse::OTHERS) if added.key?(PostgresUse::ROLE) && PostgresUse.typed(@inputs) == PostgresUse::OTHERS
    # The name its password would get, which submit! takes under the lock.
    @makes_password = MadePassword.asked?(added)
    added = MadePassword.named(added, MadePassword.next_name(added)) if makes_password?
    found = current.merge(added)
    return found unless backup_part?

    backup = self.class.backup_inputs(backups, found[service])
    backup ? found.merge(BACKUP_ROLE => backup) : found
  end

  # The fleet agent's inputs: the release chosen, else the latest Fleet Security serves (none while they can't be read, which
  # agent_refusal then refuses).
  def agent_inputs(inputs)
    latest = agent_releases.latest
    inputs["version"].blank? && latest ? inputs.merge("version" => latest) : inputs
  end

  def refuse_without_code
    errors.add(:base, MadePassword::NO_CODE)
    nil
  end

  def make_password!(actor)
    return unless makes_password?

    @made_password = MadePassword.make!(services, actor:, host: instance.dns_name)
    @services = MadePassword.named(services, made_password.secret_name)
  end

  # Whether the service's backups are part of it (the backup role's part_of), so its install sets them.
  def backup_part? = catalog.parts_of(service).map(&:name).include?(BACKUP_ROLE)

  def operation_fits
    return errors.add(:base, "#{service.presence || 'That'} isn't a service the console installs here.") unless OPERATIONS.include?(operation) && entry

    installed = current.key?(service)
    return errors.add(:base, "#{entry.title} is already on #{instance.name}.") if operation == "install" && installed
    return errors.add(:base, "#{entry.title}'s routes are changed on its Tunnel tab; its name is the tunnel's in Cloudflare.") if operation == "edit" && entry.tunnel?
    return errors.add(:base, "#{entry.title} has no settings to change: its release is chosen at install, and Fleet Security upgrades and rolls it back.") if operation == "edit" && entry.agent?
    return errors.add(:base, "#{entry.title} isn't on #{instance.name}.") if operation != "install" && !installed
    return errors.add(:base, PostgresUse::STOP_FIRST) if operation == "remove" && service == PostgresUse::ROLE && PostgresUse.new(instance:).then { _1.now? || _1.changing }
    return unless operation == "remove" && dependents.any?

    errors.add(:base, "#{entry.title} can't be removed: #{dependents.map(&:title).to_sentence} #{dependents.one? ? 'needs' : 'need'} it. Remove #{dependents.one? ? 'it' : 'them'} first.")
  end

  # Its rules, by the checks of the tenant's own page (TenantAccessRequest), again under the lock.
  def reach_fits
    reach.change_parts
  rescue ArgumentError => e
    errors.add(:base, "#{e.message.upcase_first.delete_suffix('.')}.")
  end

  # The role's first check would fail without the bucket's settings (review R156-2), as BackupPolicy says.
  def backups_possible
    return unless services.key?(BACKUP_ROLE) && !current.key?(BACKUP_ROLE)
    return if Integration.for("backup_bucket").set_up?

    errors.add(:base, "Backups need the Backup bucket: set it up in Settings, Integrations, or choose None.")
  end

  def agent_possible
    problem = agent_refusal
    errors.add(:base, problem) if problem
  end

  # Cloudflare Tunnel's change needs its Terraform: the account and zone for an install, main's tunnel file for a change
  # of its routes, and no routes left for a Remove (CLOUDFLARE-TUNNEL-SERVICE).
  def tunnel_possible
    after = services[ServiceCatalog::TUNNEL]
    before = current[ServiceCatalog::TUNNEL]
    return errors.add(:base, "Remove #{instance.name}'s routes first: each one's DNS record goes with its own change.") if after.nil? && before.to_h["routes"].present?
    return unless after

    if before.nil?
      no_account = Integrations::Cloudflare.tunnel_refusal
      return errors.add(:base, no_account) if no_account

      zones = Integrations::Cloudflare.zones.to_a.map(&:name)
      errors.add(:base, "#{instance.name}'s record is in #{tunnel_zone.presence || 'no zone'}, which the Cloudflare token can't edit: Cloudflare Tunnel needs it.") unless zones.include?(tunnel_zone)
    elsif self.class.route_hostnames(after) != self.class.route_hostnames(before) && tunnel_on_main.nil?
      errors.add(:base, "No merged change wrote #{instance.name}'s tunnel file, so the console can't change its records: install Cloudflare Tunnel again.")
    end
  end

  # One repository, as the dialog sent it: one, and the chosen account's. Another account's is never taken for it.
  def runner_repository_chosen
    form = @inputs.to_h.dig(service, "target")
    return unless form.respond_to?(:to_h) && !form.is_a?(String) && (form = form.to_h.transform_keys(&:to_s))["scope"].to_s != "org"

    repository, account = form.values_at("repository", "account").map { _1.to_s.strip }
    return errors.add(:base, "Choose a repository.") if repository.empty?

    errors.add(:base, "#{repository} isn't one of #{account.presence || 'that account'}'s repositories: choose one of its own.") unless repository.split("/").first.to_s.casecmp?(account)
  end

  # The GitHub runner's new or changed target is one the GitHub App's last passing test found; its user isn't the
  # instances' admin user, and an edit doesn't change it (fixed after install). The rest is the catalog's check.
  def runner_possible
    inputs = services[ServiceCatalog::RUNNER]
    if inputs["target"] != current[ServiceCatalog::RUNNER].to_h["target"]
      problem = Integrations::GithubApp.target_refusal(RunnerTarget.parse(inputs["target"]))
      return errors.add(:base, problem) if problem
    end
    admin = Integration.for("vm_access").settings["user"]
    errors.add(:base, "#{inputs['user']} is the instances' admin user: choose another user.") if admin.present? && inputs["user"] == admin
  end

  # A placed path (VOLUME-ROLES) stays where its install put it: nothing ever moves, and no remove can move it either.
  def fixed_kept
    return errors.add(:base, "#{entry.placement_label(@fixed_placement)} is set at install: it stays where it is. Nothing ever moves.") if @fixed_placement

    errors.add(:base, "#{@fixed_changed} is fixed after install: remove #{entry.title} and install it again to change it.")
  end

  def changeable
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def services_fit_catalog
    @file = Generated::ServicesFile.new(tenant: instance.tenant, name: instance.name, services:, catalog:)
  rescue ServiceCatalog::Invalid, ArgumentError => e
    errors.add(:base, e.message.upcase_first)
  end

  # A service this change adds, or whose inputs it changes, must be one that installs on the instance's system (FR-8.7). Taking
  # one out never needs that. The fleet agent's other reasons are agent_refusal's.
  def on_its_system
    services.each do |name, inputs|
      next if current.key?(name) && current[name].to_h == inputs.to_h

      why = catalog.fetch(name).family_refusal(instance.family) and errors.add(:base, name == ServiceCatalog::FLEET_AGENT ? "#{why}." : "#{catalog.fetch(name).title}: #{why.downcase_first}.")
    end
  end

  # A new route, or a new public hostname of a service, that is an instance's DNS name (HOSTNAME-FIELD).
  def public_hostnames_free
    (HostnameUse.published_in(services) - HostnameUse.published_in(current)).each do |name|
      use = HostnameUse.of_instance(name) and errors.add(:base, "#{use.words}. Choose another hostname")
    end
  end

  # Placeable paths (VOLUME-ROLES): set at install only, on one of the instance's volumes or left on the system disk; an
  # installed service's stay as they are, whatever the change (an edit keeps them too: fixed).
  def placements_fit
    # A service whose data is on a volume stays installed (review of #354): its placement is what keeps the volume's
    # Delete refused, and an install again could start empty elsewhere while the data sits on the volume.
    (current.keys - services.keys).each do |role|
      found = catalog.entries[role] or next
      placed = found.placements.keys.filter_map { |input| [ found.placement_label(input), current[role].to_h[input] ] if current[role].to_h[input] }
      placed.each { |label, volume| errors.add(:base, "#{found.title} can't be removed: its #{label.delete_prefix("#{found.title} ")} is on #{volume}, and nothing ever moves.") }
    end
    services.each do |role, inputs|
      found = catalog.entries[role] or next
      found.placements.each_key do |input|
        placed = inputs.to_h[input]
        if current.key?(role) && !moves?(role, input)
          next if placed == current[role].to_h[input]

          errors.add(:base, "#{found.placement_label(input)} is set at install: it stays on #{current[role].to_h[input] || 'the system disk'}. Nothing ever moves.")
        elsif placed && !volume_names.include?(placed)
          errors.add(:base, "#{found.placement_label(input)} can't go on #{placed}: it isn't one of #{instance.name}'s volumes.")
        end
      end
    end
  end

  # Whether the change moves this path's data (MountMoveRequest::Placement): no other may change where it is.
  def moves?(_role, _input) = false

  # No input on a volume an open change deletes (VOLUME-DISKS part 3): its data would go with the volume. While one is being
  # detached no change of the instance's services at all: its containers could take the volume again (VOLUME-DELETE-ATTACHED).
  def volumes_kept
    detach = ChangeRequest.pending.find_by(kind: "volume_detach", root: instance.tenant, target_path: instance.instance_file) || ChangeRequest.detaching_on(instance.tenant, instance.name)
    return errors.add(:base, "#{detach.detach_first}.") if detach

    ChangeRequest.pending.where(kind: "volume_delete", root: instance.tenant, target_path: instance.instance_file).find_each do |change|
      mount = "/srv/#{File.basename(change.volume_path, '.vmdk')}"
      users = Volume.users(services, mount)
      errors.add(:base, "#{Volume.users_sentence(users, mount)}, which change ##{change.id} deletes") if users.any?
    end
  end

  def console_database_kept
    problem = self.class.console_refusal(instance.tenant, instance.name, services, before: current)
    errors.add(:base, problem) if problem
  end

  # A secret input names a service secret that is set, and not one the worker's own settings use (review R152-7).
  def secrets_named_well
    problem = self.class.secret_problem(makes_password? ? services.except(MadePassword::ROLE) : services)
    errors.add(:base, problem) if problem
  end

  def something_changes
    errors.add(:base, "These are the services main has already: nothing to change.") if @file.services == current
  end
end
