module Runs
  # What a change does, in plain facts, from its checked plan (CHANGE-PAGE, FR-S.2). The worker makes it while it holds
  # the plan's JSON and stores it in the update that sets plan_hash (ChangeRequest#waiting_on!), so an operator approves
  # on a summary of exactly what the approval binds to.
  #
  # Every action of every root's plan, and every output it changes, is one of two things:
  #
  # - described: a rule for this kind of change, this resource and every setting the action changes. It adds rows (label,
  #   before, after) and effects;
  # - anything else: listed whole in "also", by address, action and each changed setting. A setting, a resource type, an
  #   action or an address no rule knows lands here, so nothing is ever left out. complete ("Nothing else changes") is
  #   true only when also is empty, and never for a services change, whose check can't prove it.
  #
  # Values Terraform marks sensitive are never read (Runs::PlanAction), and one without a rule is shown only when its
  # setting is known to hold no secret (Runs::PlanSettings.readable?).
  #
  # The stored form: { "rows" => [{ "label", "was", "value", "note", "lines", "gone" }], "effects" => [{ "level", "text" }],
  # "also" => [{ "address", "root", "action", "changes" => [{ "name", "was", "value", "note" }] }], "complete", "nothing",
  # "destroys", "power_off" => [names], "log" }.
  class ChangeSummary
    # What the change does can't be told from what the worker has: it has no summary.
    class Unknown < StandardError; end

    include InstanceRules
    include CloudflareRules
    include FirewallRules
    include MoveRules
    include TenantRules
    include ServiceRules

    # plan: a TerraformPlan or a CombinedPlan, or nil for a services change with no Terraform. services: what a services
    # change's check found, or the services a request installs (ServiceRules).
    def self.for(change, plan, services: nil) = new(change, plan, services:).to_h

    def initialize(change, plan, services: nil)
      @change = change
      @plans = if plan.nil? then {}
      elsif plan.respond_to?(:plans) then plan.plans
      else { change.roots.first => plan }
      end
      @services = services
      @name = change.instance_name
      @rows = []
      @effects = []
      @also = []
      @power_off = plan ? plan.powering_off : []
      @off_already = plan ? plan.off_already : []
    end

    def to_h
      actions = @plans.flat_map { |root, plan| plan.resource_changes.map { PlanAction.new(_1, root:) } }
      outputs = @plans.flat_map { |root, plan| plan.output_changes.map { |name, change| [ root, name, change ] } }
      @actions = actions
      about
      actions.each { |action| list(action) unless action.managed? && !action.deposed? && described?(action) }
      about_services if @change.kind == "request" # after the instance they go on
      outputs.each { |root, name, change| list_output(root, name, change) unless output_described?(root, name, change) }
      @plans.each { |root, plan| plan.unread_changes.each { |section, address| @also << { "address" => address.to_s, "root" => Tenants::Roots.label(root), "action" => section.humanize(capitalize: false), "changes" => [] } } }
      marked
      restarts
      services = @change.kind == "services"
      { "rows" => @rows, "effects" => @effects.uniq, "also" => @also, "complete" => !services && @also.empty?, "nothing" => !services && actions.empty? && outputs.empty? && @also.empty?,
        "destroys" => actions.any?(&:destroys?) || outputs.any? { |_, _, change| Array(change["actions"]).include?("delete") }, "power_off" => @power_off, "log" => @read_log == true }.merge(services_baseline)
    end

    private

    # Each kind's rules, by the module that has them. A kind that isn't here describes nothing.
    ABOUT = { "services" => :about_services, "move" => :about_move, "tenant" => :about_tenant, "tenant_root" => :about_tenant_root,
              "access_migrate" => :about_migration }.freeze
    RULES = { "request" => :request?, "resize" => :resize?, "retire" => :retire?, "volume_add" => :volume_added?, "volume_attach" => :volume_added?, "volume_grow" => :volume_grown?,
              "volume_delete" => :volume_deleted?, "services" => :tunnel?, "access" => :access?, "access_migrate" => :migrated?, "access_control" => :access_control?,
              "access_list" => :access_list?, "tenant" => :tenant?, "move" => :move?, "rebuild" => :rebuild? }.freeze

    # What the change is about besides its plan's actions.
    def about = ABOUT.key?(@change.kind) && send(ABOUT.fetch(@change.kind))

    def described?(action) = marker?(action).present? || by_kind?(action)

    def by_kind?(action) = RULES.key?(@change.kind) && send(RULES.fetch(@change.kind), action) == true

    # Adds a row, unless the plan doesn't say what it is about: then nothing is described, and the action is listed.
    def row(label, value, was: nil, note: nil, lines: nil, gone: false)
      return false if label.blank? || (value.blank? && lines.nil?)

      @rows << { "label" => label, "was" => was&.to_s, "value" => value.to_s, "note" => note.presence, "lines" => lines, "gone" => gone || nil }.compact
      true
    end

    def gone(label, was, note: nil) = row(label, "Deleted", was:, note:, gone: true)

    # level: "bad" (something is lost, for good), "warn" (something stops for a while), or "note".
    def effect(level, text)
      @effects << { "level" => level, "text" => text }
      true
    end

    # Whether the rule covers every setting the action changes.
    def covers?(action, *known) = PlanSettings.left_over(action, known).empty?

    # In the change's own instance's module.
    def own?(action, resource) = action.address == "module.#{@name}.#{resource}"

    # An action no rule describes, whole: every setting it changes by name, and its value where it may be shown. One
    # that creates leaves out what nobody set; one that only deletes says so.
    def list(action)
      leaves = if action.delete? || action.forget? then []
      else action.changed.reject { action.create? && !_1.unknown && PlanSettings.unset?(action.type, _1) }
      end
      leaves = leaves.reject { action.create? && _1.unknown && (PlanSettings.provider_only?(action.type, _1) || !PlanSettings.readable?(action, _1)) }
      @also << { "address" => action.address, "root" => Tenants::Roots.label(action.root), "action" => action.words, "changes" => leaves.map { listed(action, _1) } }
    end

    def listed(action, leaf)
      return { "name" => leaf.name, "note" => PlanAction::HIDDEN } if leaf.hidden
      return { "name" => leaf.name, "note" => "a value not shown here" } unless PlanSettings.readable?(action, leaf)

      { "name" => leaf.name, "was" => (shown(leaf.before) unless action.create?), "value" => leaf.unknown ? PlanAction::LATER : shown(leaf.after) }.compact
    end

    def shown(value)
      case value
      when nil, "" then "none"
      when Array then value.empty? ? "none" : value.join(", ")
      when Hash then "none" # only an empty one is a setting by itself
      else value.to_s
      end
    end

    # An output's value is never shown: nothing says what it holds.
    def list_output(root, name, change)
      @also << { "address" => "output #{name}", "root" => Tenants::Roots.label(root), "action" => PlanAction.new({ "change" => change }, root:).words, "changes" => [] }
    end

    # The change's own instance's address, or its tunnel's credential, which come and go with it; the host's list of port
    # groups, with a tenant's.
    def output_described?(root, name, change)
      actions = Array(change["actions"])
      return name == "port_groups" && Tenants::Roots.host?(root) if @change.kind == "tenant"
      return false unless root == @change.root || root == @change.source_root
      return actions == %w[create] || actions == %w[delete] if name == "tunnel_#{@name}_credential" && %w[services retire].include?(@change.kind)

      name == "#{@name}-ipv4"
    end

    # The instances the plan powers off, by the same facts as the approval's confirmation (TerraformPlan#power_off?), so
    # one changed on main's behalf is named too. One that is off already stays off.
    def restarts
      on = @power_off - @off_already
      effect("warn", "#{on.to_sentence} #{on.one? ? 'restarts' : 'restart'}") if on.any?
      @off_already.each { effect("note", "#{_1} is off and stays off") }
      @effects.sort_by!.with_index { |found, i| [ %w[warn bad note].index(found["level"]), i ] }
    end

    def gb(value) = value.is_a?(Numeric) ? "#{value} GB" : value.to_s

    # Memory, which vSphere counts in MB.
    def memory(value)
      return value.to_s unless value.is_a?(Numeric)

      (value % 1024).zero? ? "#{value / 1024} GB" : "#{value} MB"
    end

    # A DNS record's full name: the zone's, as the plan read it, after the record's.
    def fqdn(action, side)
      name = action.public_send(side, "name").to_s
      id = action.public_send(side, "zone_id")
      zone = plan_of(action).resources_of("cloudflare_zone", data: true).values.find { id.present? && [ _1["id"], _1["zone_id"] ].include?(id) }&.dig("name")
      zone.nil? || name == zone || name.end_with?(".#{zone}") ? name : "#{name}.#{zone}"
    end

    def plan_of(action) = @plans.fetch(action.root)
  end
end
