module Runs
  # What a change does, in plain facts, from its checked plan (CHANGE-PAGE, FR-S.2). The worker makes it while it holds
  # the plan's JSON and stores it in the update that sets plan_hash (ChangeRequest#waiting_on!), so an operator approves
  # on a summary of exactly what the approval binds to.
  #
  # Every action of every root's plan, and every output it changes, is one of two things:
  #
  # - described: a rule for this kind of change and this resource takes it, and each setting it changes is really in the
  #   rows and effects, before and after (vouched?), or is on the short list of harmless ones (Harmless);
  # - anything else: listed in "also", by address and action. One a rule describes but for a setting or two is listed with
  #   those only, as its rows say the rest; any other is listed whole, with each changed setting. A setting, a resource
  #   type, an action or an address no rule knows lands here, so nothing is ever left out. complete ("Nothing else changes") is
  #   true only when also is empty, and never for a services change, whose check can't prove it.
  #
  # Values Terraform marks sensitive are never read (Runs::PlanAction), and one without a rule is shown only when its
  # setting is known to hold no secret (Runs::PlanSettings.readable?).
  #
  # The stored form: { "rows" => [{ "label", "was", "value", "note", "lines", "gone", "technical" }], "effects" => [{ "level", "text" }],
  # "also" => [{ "address", "root", "action", "changes" => [{ "name", "was", "value", "note" }] }], "complete", "nothing",
  # "destroys", "power_off" => [names], "log" }.
  class ChangeSummary
    # What the change does can't be told from what the worker has: it has no summary.
    class Unknown < StandardError; end

    include Harmless
    include InstanceRules
    include CloudflareRules
    include FirewallRules
    include ExposureRules
    include MoveRules
    include RailMoveRules
    include RenameRules
    include TenantRules
    include PutBackRules
    include ServiceRules
    include OnlineRules

    # plan: a TerraformPlan or a CombinedPlan, or nil for a services change with no Terraform. services: what a services
    # change's check found, or the services a request installs (ServiceRules).
    # kept: the hostnames that lose their sign-in in git, and that Cloudflare asks one for all the same (CloudflareRules).
    def self.for(change, plan, services: nil, kept: []) = new(change, plan, services:, kept:).to_h

    def initialize(change, plan, services: nil, kept: [])
      @change = change
      @kept = kept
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
      @found_off = plan ? plan.found_off : []
      @texts = Hash.new { |held, action| held[action] = [] }.compare_by_identity # what each action's rule wrote
      @said = Hash.new { |held, action| held[action] = {} }.compare_by_identity # each setting's words, by side
      @parts = {}.compare_by_identity
      @through = {}.compare_by_identity
    end

    def to_h
      @actions = @plans.flat_map { |root, plan| plan.resource_changes.map { PlanAction.new(_1, root:) } }
      outputs = @plans.flat_map { |root, plan| plan.output_changes.map { |name, change| [ root, name, change ] } }
      about
      ruled = @actions.select { |action| action.managed? && !action.deposed? && by_rule?(action) }
      about_ssh_keys if @change.console_key && ruled.any? { own?(_1, "vsphere_virtual_machine.this") }
      about_services if @change.kind == "request" # after the instance they go on
      nothing_planned
      # Only once every rule has written, since one thing's setting may be said in another's row.
      @actions.each do |action|
        described = ruled.any? { _1.equal?(action) }
        next if described && vouched?(action)

        list(action, but: (unsaid(action) if described && said?(action) && !action.delete? && !action.forget?))
      end
      outputs.each { |root, name, change| list_output(root, name, change) unless output_described?(root, name, change) }
      @plans.each { |root, plan| around(root, plan) }
      marked
      restarts
      services = @change.kind == "services"
      { "rows" => @rows, "effects" => @effects.uniq, "also" => @also, "complete" => !services && @also.empty?, "nothing" => !services && @actions.empty? && outputs.empty? && @also.empty? && !@carries_on,
        "destroys" => @actions.any?(&:destroys?) || outputs.any? { |_, _, change| Array(change["actions"]).include?("delete") }, "power_off" => @power_off, "log" => @read_log == true }.merge(services_baseline, @puts_key.to_h)
    end

    private

    # Each kind's rules, by the module that has them. A kind that isn't here describes nothing.
    ABOUT = { "services" => :about_services, "move" => :about_move, "rename" => :about_rename, "rail_move" => :about_rail_move, "tenant" => :about_tenant, "tenant_root" => :about_tenant_root,
              "access_migrate" => :about_migration, "put_back" => :about_put_back, "deploy_key" => :about_deploy_key, "ssh_key" => :about_ssh_key,
              "access_control" => :about_access_control }.freeze
    RULES = { "request" => :request?, "resize" => :resize?, "retire" => :retire?, "volume_add" => :volume_added?, "volume_attach" => :volume_added?, "volume_grow" => :volume_grown?,
              "volume_delete" => :volume_deleted?, "volume_detach" => :volume_detached?, "services" => :services_plan?, "access" => :access?, "access_migrate" => :migrated?, "access_control" => :access_control?,
              "access_list" => :access_list?, "tenant" => :tenant?, "move" => :move?, "rename" => :rename?, "rail_move" => :rail_move?, "rebuild" => :rebuild?, "put_back" => :put_back? }.freeze

    # What the change is about besides its plan's actions.
    def about = ABOUT.key?(@change.kind) && send(ABOUT.fetch(@change.kind))

    # Whether a rule takes the action. That isn't enough for it to count as described: vouched? checks the rule's words.
    def by_rule?(action)
      @acting = action
      return true if marker?(action).present?

      @change.exposure ? exposure?(action) == true : RULES.key?(@change.kind) && send(RULES.fetch(@change.kind), action) == true
    ensure
      @acting = nil
    end

    # Whether every setting the action changes is on the page: its value before and its value after, in words that
    # differ and that a row or an effect really has. The one way past that is HARMLESS, a short list with a reason each.
    # So a rule that takes an action and leaves a setting out can't make the summary say nothing else changes.
    def vouched?(action)
      return said?(action) if action.delete? || action.forget?
      # A Detach's plan was checked to be that one disk gone and nothing else but what its place in the list gives the others
      # (TerraformPlan#detach_refusal), which isn't a change of theirs.
      return true if @change.detach? && said?(action)
      return false if action.create? && !said?(action)
      return false if action.update? && action.changed.all? { PlanSettings.provider_only?(action.type, _1) }

      unsaid(action).empty?
    end

    # Whether a row or an effect is about the action.
    def said?(action) = @parts.key?(action) || @texts[action].any?

    # The settings it changes that neither the page's words nor a reason accounts for.
    def unsaid(action)
      action.changed.reject { |leaf| (PlanSettings.nobodys?(action, leaf) && !switch?(action, leaf)) || harmless?(action, leaf) || told?(action, leaf) || renamed?(action, leaf) }
    end

    def told?(action, leaf)
      return false if leaf.hidden

      was, now = said_of(action, leaf.path)
      # A disk that comes or goes is said by its volume; its other settings when it comes still have to be said.
      return written?(action, leaf, @said[action].dig([ "disk", leaf.path[1], "path" ], :before)) if leaf.dropped
      return written?(action, leaf, now) if action.create? || leaf.added

      written?(action, leaf, was) && written?(action, leaf, now) && was != now
    end

    # A block's or a list's words cover what is in it.
    def said_of(action, path)
      found = path.size.downto(1).filter_map { @said[action][path.first(_1)] }.first.to_h
      found.values_at(:before, :after)
    end

    # Whether the words are in what the action's rule wrote, as whole words, not part of a longer name or number; for a
    # setting said through another's row, in anything written.
    def written?(action, leaf, words)
      return false if words.blank?

      elsewhere = @through[action].to_a.any? { leaf.path.first(_1.size) == _1 }
      whole = /(?<!\w|\w[.\-\/:])#{Regexp.escape(words)}(?!\w|[.\-\/:]\w)/
      (elsewhere ? @texts.values.flatten : @texts[action]).any? { _1.match?(whole) }
    end

    # A setting's value on one side, in words for a row or an effect, remembered as what says it. The block puts it in
    # words; without one it is the value itself.
    def say(action, side, *path)
      value = action.public_send(side, *path)
      words = [ PlanAction::HIDDEN, PlanAction::LATER ].include?(value) || !block_given? ? value : yield(value)
      tell(action, side, *path, words.to_s)
    end

    # The same for words a rule worked out from more than the value: the allow list a policy's ID is of.
    def tell(action, side, *path, words)
      (@said[action][path] ||= {})[side] = words
      words
    end

    # The setting is said in another's row: an alias in the rule that uses it, a disk in its volume's row.
    def through(action, *path) = (@through[action] ||= []) << path

    # The action goes with another that has its row (a policy with its hostname). why: for whoever reads the rule.
    def part_of(action, _why) = @parts[action] = true

    def row(label, value, was: nil, note: nil, lines: nil, gone: false)
      return false if label.blank? || (value.blank? && lines.nil?) # the plan doesn't say what it is about

      tenant = Tenants::Roots.label(@acting.root) if @acting && @change.puts_back_several?
      @rows << { "label" => label, "was" => was&.to_s, "value" => value.to_s, "note" => note.presence, "lines" => lines, "gone" => gone || nil, "tenant" => tenant }.compact
      written(label, was, value, note, *lines)
    end

    def written(*texts)
      @texts[@acting].concat(texts.compact.map(&:to_s))
      true
    end

    def gone(label, was, note: nil) = row(label, "Deleted", was:, note:, gone: true)

    # level: "bad" (something is lost, for good), "warn" (something stops for a while), or "note".
    def effect(level, text)
      @effects << { "level" => level, "text" => text }
      written(text)
    end

    # In the change's own instance's module.
    def own?(action, resource) = action.address == "module.#{@name}.#{resource}"

    # What an empty plan's approval still does, when it isn't nothing.
    def nothing_planned
      return carries_on_growing if @change.kind == "volume_grow"
      return carries_on_deleting if @change.kind == "volume_delete"

      carries_on_rebuilding if @change.kind == "rebuild"
    end

    # What else the plan says about itself: that it isn't whole, sections nothing here reads, what changed outside
    # Terraform before it, and records that only move.
    def around(root, plan)
      label = Tenants::Roots.label(root)
      @also << { "address" => "The plan", "root" => label, "action" => "isn't complete: #{plan.unfinished}", "changes" => [] } if plan.unfinished
      plan.unread_changes.each { |section, address| @also << { "address" => address.to_s, "root" => label, "action" => section.humanize(capitalize: false), "changes" => [] } }
      plan.acted_on_drift.each { |change| list_drift(PlanAction.new(change, root:)) }
      moved = @change.kind == "rename" ? 0 : plan.only_moved.size # which is what a rename does, and its check held each to it
      effect("note", "#{moved} #{'record'.pluralize(moved)} in Terraform's state #{moved == 1 ? 'is' : 'are'} renamed, which changes nothing else") if moved.positive?
    end

    # Something changed by hand, or by itself, that this plan then acts on. What only the provider keeps isn't a change.
    # One the plan sets again is in its own action already, from what it was changed to.
    def list_drift(action)
      again = @actions.find { _1.root == action.root && _1.address == action.address }.changed.map(&:path)
      leaves = action.delete? ? [] : action.changed.reject { Drift.same_outside?(_1.before, _1.after) || PlanSettings.provider_only?(action.type, _1) || again.include?(_1.path) || (action.type == "vsphere_virtual_machine" && _1.key == "disk[].size" && harmless?(action, _1)) }
      return if leaves.empty? && !action.delete?

      @also << { "address" => action.address, "root" => Tenants::Roots.label(action.root), "action" => action.delete? ? "was deleted outside Terraform" : "was changed outside Terraform", "own" => own_thing?(action.address),
                 "changes" => leaves.map { listed(action, _1) } }.compact
    end

    # An action no rule describes, whole: every setting it changes by name, and its value where it may be shown. One
    # that creates leaves out what nobody set, of a type whose settings are known, but not a switch the console has the
    # other way; and one made again what only the provider keeps, which is new each time; one that only deletes says so.
    # but: the only settings the page doesn't say of one a rule describes, which are then all that is listed.
    def list(action, but: nil)
      leaves = but.presence || whole(action)
      @also << { "address" => action.address, "root" => Tenants::Roots.label(action.root), "action" => action.words, "own" => own_thing?(action.address), "changes" => leaves.map { listed(action, _1) } }.compact
    end

    def whole(action)
      return [] if action.delete? || action.forget?

      leaves = action.changed.reject { action.create? && set_by_nobody?(action, _1) && (!switch?(action, _1) || harmless?(action, _1)) }
      action.replace? ? leaves.reject { PlanSettings.provider_only?(action.type, _1) } : leaves
    end

    def set_by_nobody?(action, leaf)
      known = PlanSettings::READABLE.key?(action.type)
      return known ? PlanSettings.unset?(action.type, leaf) : leaf.after.nil? unless leaf.unknown

      !known || PlanSettings.provider_only?(action.type, leaf) || !PlanSettings.readable?(action, leaf)
    end

    # Whether the address is one of the change's own things, so an action listed there isn't from outside the request.
    def own_thing?(address)
      return true if @change.puts_back? # everything in its root

      own = [ *own_access_modules.map { "module.#{_1}." }, "module.#{@name}.", "module.tunnel_#{@name}.", "module.access_control_#{@name}.", "module.access_#{@name}.", *("#{@change.sign_in_module}." if @change.signs_in?), "vsphere_virtual_disk.#{@name}_", *(@change.takes_over.keys | @change.leaves_records.keys).map { Generated::TunnelFile.record_address(_1) } ]
      own += TenantRail.keys_of(@change.tenant_key).flat_map { [ %(module.tenant["#{_1}"].), %(vsphere_host_port_group.tenant["#{_1}"]) ] } if @change.kind == "tenant"
      own.any? { address.start_with?(_1) } || nil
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
      return renamed_output?(name, actions) if @change.kind == "rename"
      return actions == %w[create] || actions == %w[delete] if name == "tunnel_#{@name}_credential" && %w[services retire].include?(@change.kind)

      name == "#{@name}-ipv4"
    end

    # The instances the plan powers off, by the same facts as the approval's confirmation (TerraformPlan#power_off?), so
    # one changed on main's behalf is named too. One that is off already
    # stays off, unless it is turned on before the worker gets to it.
    def restarts
      on = @power_off - @off_already - @found_off
      effect("warn", "#{on.to_sentence} #{on.one? ? 'restarts' : 'restart'}") if on.any?
      @found_off.each { effect("note", "#{_1} is off. It is turned on for this, then off again") }
      (@off_already - @found_off).each { effect("note", "#{_1} is off. If it's turned on before this, it restarts") }
      @effects.sort_by!.with_index { |found, i| [ %w[warn bad note].index(found["level"]), i ] }
    end

    def gb(value) = value.is_a?(Numeric) ? "#{value} GB" : value.to_s

    # Memory, which vSphere counts in MB.
    def memory(value)
      return value.to_s unless value.is_a?(Numeric)

      (value % 1024).zero? ? "#{value / 1024} GB" : "#{value} MB"
    end

    # A DNS record's full name: the zone's, as the plan read it, after the record's. It says the zone only when it knows it.
    def fqdn(action, side)
      id = action.public_send(side, "zone_id")
      zone = plan_of(action).resources_of("cloudflare_zone", data: true).values.find { id.present? && [ _1["id"], _1["zone_id"] ].include?(id) }&.dig("name")
      full = say(action, side, "name") { |name| zone.nil? || name == zone || name.to_s.end_with?(".#{zone}") ? name : "#{name}.#{zone}" }
      say(action, side, "zone_id") { full } if zone
      full
    end

    def plan_of(action) = @plans.fetch(action.root)
  end
end
