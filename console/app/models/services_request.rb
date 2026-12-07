# Change an instance's services (P4-INSTALL, FR-4.2, FR-4.3; mockup services.html): which catalog services it has and
# their inputs, checked against the catalog as the worker last recorded it from main, and proposed as a change that
# writes its instance_<name>.services.yml. Ansible checks it before approval and applies it after the merge. A secret
# input names an environment variable (Settings, Service secrets), never a value. Removing a service from the file stops
# the console managing it; Ansible doesn't uninstall it (each entry's uninstall says what to do by hand).
class ServicesRequest
  include ActiveModel::Model

  attr_reader :instance, :services

  validate :changeable
  validate :services_fit_catalog, if: -> { errors.none? }
  validate :something_changes, if: -> { errors.none? }

  # selected: { role => "1" } for the services to have. inputs: { role => { input => text } } as typed, a list's items
  # separated by commas or spaces.
  def initialize(instance:, selected: nil, inputs: nil)
    @instance = instance
    @selected = selected
    @inputs = inputs
    @services = selected.nil? ? current : parse
  end

  def catalog
    return @catalog if defined?(@catalog)

    @catalog = begin
      StoredCatalog.catalog
    rescue ServiceCatalog::Invalid
      nil
    end
  end

  def recorded = InstanceService.for(instance)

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

    nil
  end

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending.find_by(target_path: Generated::ServicesFile.path_for(instance.project, instance.name))
  end

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      names = services.keys
      title = names.empty? ? "Remove #{instance.name}'s services (#{instance.project})" : "Services on #{instance.name} (#{instance.project}): #{names.join(', ')}"
      ChangeRequest.propose!(project: instance.project, title: title.first(120), kind: "services",
                             files: [ { "services" => { "name" => instance.name, "services" => services } } ], actor:,
                             audit: { "services" => [ current.keys, names ] })
    end
  end

  private

  def reset_checks
    remove_instance_variable(:@pending_change) if defined?(@pending_change)
  end

  def parse
    chosen = @selected.to_h.select { |_, on| on.to_s == "1" }.keys.map(&:to_s)
    chosen.index_with do |service|
      typed = @inputs.to_h.fetch(service, {}).to_h
      spec = catalog&.entries&.dig(service)&.inputs || {}
      typed.each_with_object({}) do |(input, text), values|
        text = text.to_s.strip
        next if text.empty?

        values[input.to_s] = case spec.dig(input.to_s, "type")
        when "identifiers", "labels" then text.split(/[\s,]+/).reject(&:empty?)
        when "secret" then { "secret" => text }
        else text
        end
      end
    end
  end

  def changeable
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def services_fit_catalog
    @file = Generated::ServicesFile.new(project: instance.project, name: instance.name, services:, catalog:)
  rescue ServiceCatalog::Invalid, ArgumentError => e
    errors.add(:base, e.message.upcase_first)
  end

  def something_changes
    errors.add(:base, "These are the services main has already: nothing to change.") if @file.services == current
  end
end
