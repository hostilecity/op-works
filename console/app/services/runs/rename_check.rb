module Runs
  # The rename check (INSTANCE-RENAME, "It never destroys the instance or a volume"): what each plan of a rename may do,
  # checked on every one: at the proposal, on the merged commit before the apply, and again each time it is tried again.
  # Nothing is on a list of things refused: whatever isn't on the short list of what a rename does is, by address, before
  # anything is applied. So no plan of it deletes or replaces a VM, a volume or a disk, protected or not.
  #
  # - its tenant's root: the VM moved from module.<old> and updated in place in its name alone; its DNS record replaced,
  #   the old one deleted before the new one is made, with only its name different, or left alone; its tunnel's and
  #   Cloudflare Access's modules moved with no change; its address's and its tunnel credential's outputs renamed.
  # - the network project: its aliases moved, and its aliases and the rules that name it updated in place, each setting
  #   that names it from the old name to the new, and none other.
  #
  # The first plan, which the approval binds, must do all of it. One made after an apply was started (first: false) may
  # hold less, and may create the record when the old one is gone already.
  #
  # TerraformPlan#disk_refusals runs on every plan as well (ChangeRequestWork#refuse_disk_changes!). Two checks that don't
  # know each other: this one doesn't rely on that.
  class RenameCheck
    REPLACED = %w[delete create].freeze # in that order: never create_before_destroy
    ALIAS = "opnsense_firewall_alias".freeze
    FILTER = "opnsense_firewall_filter".freeze
    FORWARD = "opnsense_firewall_nat_port_forward".freeze
    RULE = /\Amodule\.access_tenant_(?<tenant>[a-z][a-z0-9-]*)\.(?<set>#{ALIAS}\.(?:hosts|ports|sources)|#{FILTER}\.(?:targets|internet|openings)|#{FORWARD}\.internet)\["(?<key>[^"]+)"\]\z/

    def initialize(change, first:)
      @change = change
      @first = first
      @old = change.renamed_from
      @new = change.instance_name
      @old_dns = change.dns_from
      @new_dns = change.dns_to
      @old_label, @new_label = [ @old_dns, @new_dns ].map { _1.to_s.split(".").first }
      @rules = change.files.filter_map { _1["tenant_access"] }.to_h { [ _1["tenant"], _1["state"] ] }
    end

    # Raises Runs::Failure (refused) when a root's plan does anything else. plan: a TerraformPlan, or a CombinedPlan.
    def check!(plan)
      plans = plan.respond_to?(:plans) ? plan.plans : { @change.root => plan }
      plans.each do |key, root|
        wrong = refusals(key, root)
        next if wrong.empty?

        raise Runs::Failure.new("refused", "#{Tenants::Roots.label(key)}'s plan would #{wrong.first(3).to_sentence}, which this rename never does. #{way_on(root)}", plan_again: true)
      end
    end

    # What to do about it. Once the rename is merged, applying main would apply it unchecked: what differs is then something
    # changed by hand, to be put back where it was.
    PLACES = { "vsphere_" => "ESXi", "opnsense_" => "OPNsense", "cloudflare_" => "Cloudflare" }.freeze

    def way_on(plan)
      return "If main holds a change that wasn't applied, apply it first, then try again. Nothing was changed" unless @change.merged?

      types = plan.managed_changes.map { _1["type"].to_s }
      places = PLACES.select { |prefix, _| types.any? { |type| type.start_with?(prefix) } }.values
      "Something was changed by hand: put it back#{" in #{places.to_sentence(two_words_connector: ' or ', last_word_connector: ' or ')}" if places.any?}, then try again. Don't apply main. Nothing more was changed"
    end

    # What the root's plan would do that the rename may not, in words; empty when it may.
    def refusals(key, plan)
      tenant = key == @change.root
      actions = plan.resource_changes.reject { TerraformPlan.marker_create?(_1) }.map { PlanAction.new(_1, root: key) }
      wrong = [ ("stop before it is whole: #{plan.unfinished}" if plan.unfinished), *plan.unread_changes.map { |section, address| "do more than it says (#{section.humanize(capitalize: false)}: #{address})" } ].compact
      wrong += plan.moves.filter_map { |to, from| "move #{from} to #{to}" unless moved_to(from) == to }
      wrong += actions.filter_map { |action| tenant ? tenant_refusal(action, plan) : network_refusal(action) }
      wrong += plan.output_changes.reject { |name, change| tenant && outputs[name] == change["actions"] }.map { |name, change| "#{Array(change['actions']).join(' and ')} output #{name}" }
      wrong + (tenant && @first ? undone(actions, plan) : [])
    end

    private

    def vm = "module.#{@new}.vsphere_virtual_machine.this"

    def record = "module.#{@new}.cloudflare_record.this[0]"

    def does(action, more = nil)
      verbs = [ ("import" if action.import?), *(action.actions - %w[no-op]) ].compact
      "#{verbs.join(' and ')} #{action.address}#{' (a leftover copy)' if action.deposed?}#{more}#{differs(action) if more.nil?}"
    end

    # After the merge, what is different now, for whoever puts it back: " (memory is 8192, not 4096)". Only a setting that
    # may be shown.
    def differs(action)
      return unless @change.merged? && action.update? && !action.deposed?

      leaves = action.changed.reject { _1.unknown || PlanSettings.provider_only?(action.type, _1) }
      said = leaves.first(3).map { |leaf| !leaf.hidden && PlanSettings.readable?(action, leaf) ? "#{leaf.name} is #{shown(leaf.before)}, not #{shown(leaf.after)}" : leaf.name }
      " (#{said.to_sentence})" if said.any?
    end

    def shown(value) = value.nil? || value == "" || value == [] ? "unset" : Array(value).join(", ")

    # Where a thing that a rename moves goes, or nil for any other. Exactly the VM's own module, its tunnel's and its
    # Cloudflare Access's, and its aliases in its tenant's rules.
    def moved_to(from)
      return nil unless @change.name_changes?

      prefix = [ "module.#{@old}.", "module.tunnel_#{@old}.", "module.access_control_#{@old}." ].find { from.start_with?(_1) }
      return from.sub(prefix, prefix.sub(/#{Regexp.escape(@old)}\.\z/, "#{@new}.")) if prefix

      match = RULE.match(from)
      return nil unless match && @rules.dig(match[:tenant], "vms")&.key?(@new) && match[:set].match?(/\.(?:hosts|ports)\z/) && [ @old, match[:key].split("/", 2).first ].uniq.one?

      from.sub(%(["#{@old}), %(["#{@new}))
    end

    # The outputs a rename renames, each with the one action it may have.
    def outputs
      @outputs ||= if @change.name_changes?
        names = [ "%s-ipv4", ("tunnel_%s_credential" if @change.files.any? { _1.key?("tunnel") }) ].compact
        names.flat_map { |name| [ [ format(name, @old), %w[delete] ], [ format(name, @new), %w[create] ] ] }.to_h
      else {}
      end
    end

    # What the first plan leaves out: it would be approved as a rename and rename nothing.
    def undone(actions, plan)
      moved = plan.moves
      [ ("leave #{@old}'s name as it is" if @change.name_changes? && !(actions.any? { _1.address == vm } && moved[vm] == "module.#{@old}.vsphere_virtual_machine.this")),
        ("leave #{@old_dns} as it is" if @change.dns_changes? && actions.none? { _1.address == record }) ].compact
    end

    def tenant_refusal(action, plan)
      return does(action) if action.deposed? || action.import? || !action.managed?

      case action.address
      when vm then vm_refusal(action)
      when record then record_refusal(action, plan)
      else does(action)
      end
    end

    # The VM: in place, its name from the old to the new, and not one other setting. What only the provider keeps isn't
    # one, but that it would restart it is.
    def vm_refusal(action)
      return does(action) unless action.update? && @change.name_changes?
      return "restart #{@new}" if action.after("reboot_required") == true
      return "rename #{action.before('name')} to #{action.after('name')}" unless [ action.before("name"), action.after("name") ] == [ @old, @new ]

      beyond(action, action.changed.reject { PlanSettings.provider_only?(action.type, _1) || _1.key == "name" })
    end

    def record_refusal(action, plan)
      return does(action) unless @change.dns_changes?
      return created_record_refusal(action, plan) if action.create? && !@first
      return does(action) unless action.actions == REPLACED
      # What the provider calls it: by its label, or whole for one it imported.
      return "replace the DNS name #{action.before('name')} with #{action.after('name')}" unless [ @old_label, @old_dns ].include?(action.before("name")) && action.after("name") == @new_label

      beyond(action, action.changed.reject { PlanSettings.provider_only?(action.type, _1) || _1.key == "name" || same_content?(action, _1) || unset_both?(action, _1) || (_1.key == "allow_overwrite" && _1.after == false) })
    end

    # What the file leaves out, before and after: Cloudflare's read of a record says "", false or [] for its comment,
    # proxy and tags, where a plan of a new one says nothing (#401, the first rename on a real server).
    def unset_both?(action, leaf) = !leaf.unknown && !leaf.hidden && leaf.after.nil? && PlanSettings.unset_value?(action.type, leaf.key, leaf.before)

    # value is content's old name: the provider fills it in from it.
    def same_content?(action, leaf) = leaf.key == "value" && (leaf.unknown || leaf.after == action.after("content"))

    # The new record alone, once an earlier apply deleted the old one: with the address the VM has now, in the same zone.
    def created_record_refusal(action, plan)
      zone = plan.resources_of("cloudflare_zone", data: true).values.find { _1["name"] == @new_dns.split(".", 2).last }.to_h
      address = plan.instances.find { _1.address == "module.#{@new}" }&.ipv4
      wanted = { "name" => @new_label, "type" => "A", "content" => address, "zone_id" => zone["zone_id"].presence || zone["id"] }
      wrong = wanted.find { |setting, value| value.blank? || action.after(setting) != value }
      return "create #{action.address} with the #{wrong.first} #{action.after(wrong.first).presence || 'not known'}" if wrong

      does(action, ", through Cloudflare's proxy") if action.after("proxied") == true
    end

    def beyond(action, leaves) = ("change #{action.address}'s #{leaves.map(&:name).uniq.first(3).to_sentence}" if leaves.any?)

    # A tenant's aliases and rules: only those that name the instance, in place, and only where they name it.
    def network_refusal(action)
      match = RULE.match(action.address)
      state = match && @rules[match[:tenant]]
      return does(action) if state.nil? || !action.update? || action.deposed? || !names_it?(state, match[:set], match[:key])

      renamed = renamed_values(state)
      beyond(action, action.changed.reject { |leaf| renamed_setting?(action, match[:set], leaf, renamed) })
    end

    def names_it?(state, set, key)
      case set
      when "#{ALIAS}.hosts" then key == @new
      when "#{ALIAS}.ports" then key.start_with?("#{@new}/")
      else rules_of(state).key?(key)
      end
    end

    # The targets of rules that name it, by id: those on it, and those of a rule from it.
    def rules_of(state)
      state["rules"].flat_map { |rule| rule["targets"].map { [ rule, _1 ] } }.select { |rule, target| target["vm"] == @new || (rule["from"] == "instance" && rule["source"] == @new) }.to_h { |_, target| [ target["id"], target["vm"] ] }
                    .merge(state["openings"].to_a.select { _1["vm"] == @new }.to_h { [ _1["id"], _1["vm"] ] })
    end

    # Every value that names it, old => new: its DNS name, and its aliases' names.
    def renamed_values(state)
      file = Generated::TenantAccessFile
      ports = state.dig("vms", @new, "ports").to_h.keys
      sources = rules_of(state).select { |_, on| on == @new }.keys
      { @old_dns => @new_dns, file.host_alias(@old) => file.host_alias(@new) }
        .merge(ports.to_h { [ file.port_alias(@old, _1), file.port_alias(@new, _1) ] }, sources.to_h { [ file.source_alias(@old, _1), file.source_alias(@new, _1) ] })
    end

    # Where each kind of thing may name the instance.
    NAMED = { ALIAS => %w[name content], FILTER => %w[filter.source.net filter.destination.net filter.destination.port], FORWARD => %w[target.ip] }.freeze

    # A setting only the provider keeps, the console's own description, or one that named the instance and does again.
    # ip_protocol is read again on every change of an alias, and only means something for a list of countries.
    def renamed_setting?(action, set, leaf, renamed)
      return true if PlanSettings.provider_only?(action.type, leaf) || (leaf.key == "description" && !leaf.unknown) || (leaf.key == "ip_protocol" && action.type == ALIAS && leaf.unknown)
      return false if leaf.unknown || leaf.hidden || !NAMED.fetch(set.split(".").first).include?(leaf.key)

      Array(leaf.before).map { renamed[_1] } == Array(leaf.after)
    end
  end
end
