# Change an instance's services (P4-INSTALL, FR-4.2, FR-4.3; mockup services.html): which catalog services it has and
# their inputs, checked against the catalog as the worker last recorded it from main, and proposed as a change that
# writes its instance_<name>.services.yml. Ansible checks it before approval and applies it after the merge. A secret
# input names an environment variable (Settings, Service secrets), never a value. Removing a service from the file stops
# the console managing it; Ansible doesn't uninstall it (each entry's uninstall says what to do by hand).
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

  validate :changeable
  validate :services_fit_catalog, if: -> { errors.none? }
  validate :secrets_named_well, if: -> { errors.none? }
  validate :something_changes, if: -> { errors.none? }
  validate :operation_fits, if: -> { operation }, prepend: true
  validate :backups_possible, if: -> { errors.none? && operation == "install" }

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
  def self.install(instance:, service:, inputs: nil, backups: nil) = operate(instance, "install", service, inputs, backups)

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
    inputs
  end

  # Why the services' secret inputs can't be used, or nil: one the worker's own settings use, or one that isn't set.
  def self.secret_problem(services)
    names = services.values.flat_map { |inputs| inputs.to_h.values.filter_map { _1["secret"] if _1.is_a?(Hash) } }.uniq
    reserved = names.grep(Runs::AnsibleWork::RESERVED_ENV)
    return "#{reserved.join(', ')} can't be a service secret's name: Ansible, ssh, git or Python reads it" if reserved.any?

    missing = names - ServiceSecret.where(name: names).pluck(:name)
    "#{missing.join(', ')} #{missing.one? ? "isn't" : "aren't"} set in Settings, Service secrets: set #{missing.one? ? 'it' : 'them'} first" if missing.any?
  end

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

  # What main has now: the services file the worker last recorded.
  def current = recorded&.state == "generated" ? recorded.services : {}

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
    # Ansible beside a resize's power cycle or a retire would act on a VM that is going away or off (review R152-5).
    return "Change ##{vm_change.id} for #{instance.name} is still open: change its services once it is applied or ended." if vm_change
    return ChangeRequest.hold_refusal([ instance.tenant ]) if ChangeRequest.hold_refusal([ instance.tenant ]) # TENANT-MOVE

    nil
  end

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending.find_by(target_path: Generated::ServicesFile.path_for(instance.tenant, instance.name))
  end

  def vm_change
    return @vm_change if defined?(@vm_change)

    @vm_change = ChangeRequest.pending_for(instance) || ChangeRequest.pending_move_of(instance)
  end

  # title: the pull request's, when another form (BackupPolicy) says better what changes.
  def submit!(actor:, title: nil)
    return nil unless valid?

    RequestLock.hold(self) do
      names = services.keys
      title ||= operation_title
      title ||= names.empty? ? "Remove #{instance.name}'s services in #{instance.tenant_label}" : "Services on #{instance.name} in #{instance.tenant_label}: #{names.join(', ')}"
      ChangeRequest.propose!(root: instance.tenant, title: title.first(120), kind: "services",
                             files: [ { "services" => { "name" => instance.name, "services" => services } } ], actor:,
                             audit: { "services" => [ current.keys, names ] })
    end
  end

  # Forgets the open changes it read, so RequestLock.hold checks again under the lock (also for ServicesMainCheck).
  def reset_checks
    %i[@pending_change @vm_change].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  private

  def parse
    chosen = @selected.to_h.select { |_, on| on.to_s == "1" }.keys.map(&:to_s)
    chosen.index_with { self.class.parse_inputs(catalog, _1, @inputs) }
  end

  # One service's inputs as typed ({ role => { input => text } }), by their types in the catalog: a list's items separated
  # by commas or spaces, a secret as the name of one. An empty field is left out.
  def self.parse_inputs(catalog, service, inputs)
    typed = inputs.to_h.fetch(service, {})
    typed = {} unless typed.is_a?(Hash)
    spec = catalog&.entries&.dig(service)&.inputs || {}
    typed.each_with_object({}) do |(input, text), values|
      text = text.to_s.strip
      next if text.empty?

      values[input.to_s] = case spec.dig(input.to_s, "type")
      when "identifiers", "labels" then text.split(/[\s,]+/).reject(&:empty?)
      when "secret" then { "secret" => text }
      when "count" then text.match?(/\A\d{1,4}\z/) ? text.to_i : text
      else text
      end
    end
  end

  def operate(operation, service, backups)
    @operation = operation
    @service = service
    @backups = BACKUP_DEFAULTS.merge(backups.to_h.transform_keys(&:to_s).slice(*BACKUP_DEFAULTS.keys).compact_blank)
    @services = current
    return unless entry

    @services = case operation
    when "install" then install_services
    when "edit" then current.merge(service => self.class.parse_inputs(catalog, service, @inputs))
    else current.except(service, *catalog.parts_of(service).map(&:name))
    end
  end

  def install_services
    added = (added_dependencies + [ service ]).index_with { self.class.parse_inputs(catalog, _1, @inputs) }
    found = current.merge(added)
    return found unless backup_part?

    backup = self.class.backup_inputs(backups, found[service])
    backup ? found.merge(BACKUP_ROLE => backup) : found
  end

  # Whether the service's backups are part of it (the backup role's part_of), so its install sets them.
  def backup_part? = catalog.parts_of(service).map(&:name).include?(BACKUP_ROLE)

  def operation_fits
    return errors.add(:base, "#{service.presence || 'That'} isn't a service the console installs here.") unless OPERATIONS.include?(operation) && entry

    installed = current.key?(service)
    return errors.add(:base, "#{entry.title} is already on #{instance.name}.") if operation == "install" && installed
    return errors.add(:base, "#{entry.title} isn't on #{instance.name}.") if operation != "install" && !installed
    return unless operation == "remove" && dependents.any?

    errors.add(:base, "#{entry.title} can't be removed: #{dependents.map(&:title).to_sentence} #{dependents.one? ? 'needs' : 'need'} it. Remove #{dependents.one? ? 'it' : 'them'} first.")
  end

  # The role's first check would fail without the bucket's settings (review R156-2), as BackupPolicy says.
  def backups_possible
    return unless services.key?(BACKUP_ROLE) && !current.key?(BACKUP_ROLE)
    return if Integration.for("backup_bucket").set_up?

    errors.add(:base, "Backups need the Backup bucket: set it up in Settings, Integrations, or choose None.")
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

  # A secret input names a service secret that is set, and not one the worker's own settings use (review R152-7).
  def secrets_named_well
    problem = self.class.secret_problem(services)
    errors.add(:base, problem) if problem
  end

  def something_changes
    errors.add(:base, "These are the services main has already: nothing to change.") if @file.services == current
  end
end
