module Runs
  class ChangeSummary
    # A tenant's creation and deletion, in its steps, and an emptied legacy tenant's deletion.
    module TenantRules
      private

      POSTURES = { "public" => "Public", "protected" => "Protected", "private" => "Private" }.freeze

      def about_tenant
        @tenant = Tenants::Roots.label(@change.tenant_key)
        entry = tenant_entry
        return about_rail if @change.tenant_rail

        case @change.tenant_step
        when "create"
          return about_rails if tenant_entries.many?

          row("Name", @tenant)
          row("Posture", POSTURES.fetch(entry["posture"], entry["posture"])) if entry["posture"]
          row("Address range", entry["subnet"]) if entry["subnet"]
        when "root" then effect("note", "Nothing changes on the network")
        when "drop" then effect("warn", "#{@tenant}'s network stops working")
        when "remove"
          gone("Tenant", @tenant)
          effect("note", "Its address range is free again")
        end
      end

      # One rail of a tenant that stays (RailAddition, RailDrop).
      def about_rail
        entry = tenant_entry
        posture = Tenant.by_key(@change.tenant_key)&.posture_of(@change.tenant_rail) || @change.tenant_rail.split("/").last
        case @change.tenant_step
        when "create"
          row("Rail", POSTURES.fetch(posture), note: "#{Tenants::VM_ADDRESSES} instances")
          row("Address range", entry["subnet"]) if entry["subnet"]
          row("Opens", "Nothing yet", note: "Its rules need a second approval")
        when "drop" then gone("Rail", POSTURES.fetch(posture))
        when "remove"
          gone("Rail", POSTURES.fetch(posture))
          effect("note", "Its address range is free again")
        end
      end

      # A tenant made with several rails (ADR 0026), each network's own things in its line of one row.
      def about_rails
        postures = tenant_entries.map { _1["posture"] }
        row("Rails", TenantRail.words(postures.map { POSTURES.fetch(_1) }), note: "#{Tenants::VM_ADDRESSES} instances on each")
        row("Networks", TenantRail.words(tenant_entries.map { _1["subnet"] }))
        between = TenantRail.between(postures)
        row("Between them", "Nothing yet", note: "#{between.map { |front, behind| "#{POSTURES.fetch(front)} reaches #{POSTURES.fetch(behind)}" }.join(", and ")}, on ports you expose") if between.any?
        row("Between them", "Nothing") if between.empty?
      end

      # The tenant as the network project's plan took it, from the tenants file: each network's entry, in the rails' order.
      def tenant_entries
        @tenant_entries ||= @plans[Tenants::Roots::NETWORK]&.variable("tenants").to_h.select { |key, _| @change.tenant_rail ? key == @change.tenant_rail : TenantRail.tenant_of(key) == @change.tenant_key }.values.map(&:to_h).sort_by { Tenants::POSTURES.index(_1["posture"]).to_i }
      end

      def tenant_entry = tenant_entries.first.to_h

      def about_tenant_root
        label = Tenants::Roots.label(@change.root)
        gone("Tenant", label)
        effect("note", "It holds nothing")
      end

      def tenant?(action)
        return opened?(action) if own_access?(action) && !@change.rules_dropped.include?(action.address)
        return rule_dropped?(action) if @change.rules_dropped.include?(action.address)
        return false unless @change.tenant_rail ? action.address[TenantRail::OBJECT, :key] == @change.tenant_rail : TenantRail.object_of?(@change.tenant_key, action.address)
        return port_group?(action) if action.address.start_with?("vsphere_host_port_group.")

        case action.type
        when "opnsense_interfaces_vlan" then made_or_gone?(action) { tenant_row(tenant_entries.many? ? "VLAN" : "Network", "VLAN #{say(action, :after, 'tag')}", note: "On #{say(action, :after, 'parent')}") }
        when "opnsense_kea_subnet" then address_range?(action)
        when FirewallRules::ALIAS then made_or_gone?(action) { read_through(action, :after) }
        when FirewallRules::FILTER then (action.create? || removing?(action)) && firewall?(action) { |_, line, note, _| starting_rule(line, note) }
        end
      end

      def port_group?(action)
        made_or_gone?(action) do
          tenant_row("Port group", say(action, :after, "name"), note: "VLAN #{say(action, :after, 'vlan_id')} on #{say(action, :after, 'virtual_switch_name')}")
        end
      end

      def address_range?(action)
        return removing?(action) && gone("Address range", action.before("subnet")) if action.delete?

        made_or_gone?(action) do
          tenant_row("Address range", say(action, :after, "subnet"), note: "Gives out #{say(action, :after, 'pools') { shown(_1) }}, #{told_clients(action)}")
        end
      end

      # One thing of each network: a row of its own, or a line of one row for a tenant with several.
      def tenant_row(label, value, note:)
        unless tenant_entries.many?
          row(label, value, note:) or return false
          @rows.last["technical"] = true if @change.tenant_rail && @change.tenant_step == "create"
          return true
        end

        lines_of(label.pluralize, "#{value}, #{note.sub(/\A(?:On|Gives)/, &:downcase)}")
        @rows.find { _1["label"] == label.pluralize }["technical"] = true if @change.tenant_step == "create" # the page has them in Technical details
        true
      end

      # The ports that a rail opens as it becomes ready beside others (RailOpenings): each listed, as nothing else says so.
      def opened?(action)
        firewall?(action) { |label, line, note, _| lines_of(label == "New rule" ? "Opens" : label, [ line, note ].compact_blank.join(", ")) }
      end

      # A rule that goes with its rail: an outbound one, or what it reached on the rail behind.
      def rule_dropped?(action)
        return false unless action.delete?
        return part_of(action, "goes with its rules") if action.type == FirewallRules::ALIAS

        firewall?(action) { |_, line, note, _| lines_of("Its rules", [ line, note ].compact_blank.join(", "), counted: "rule") }
      end

      # What the network tells its instances to use, with one address said once: "gateway, DNS and
      # time server 198.51.100.1", and "no time server" for one it doesn't give.
      def told_clients(action)
        named = { "routers" => "gateway", "dns_servers" => "DNS", "ntp_servers" => "time server" }
        by_address = named.keys.group_by { |key| say(action, :after, key) { shown(_1) } }
        by_address.flat_map do |address, keys|
          words = named.values_at(*keys)
          address.empty? || address == "none" ? words.map { "no #{_1}" } : "#{words.to_sentence(last_word_connector: " and ")} #{address}"
        end.join(", ")
      end

      # Created, as the block says, or deleted in a step that removes the tenant, whose own rows say so.
      def made_or_gone?(action)
        return removing?(action) && part_of(action, @change.tenant_rail ? "goes with the rail" : "goes with the tenant") if action.delete?
        return false unless action.create?

        yield
        part_of(action, "the tenant's own, which its rows say")
      end

      def removing?(action) = action.delete? && %w[drop remove].include?(@change.tenant_step)

      # A tenant's own rules, one line each in one row.
      def starting_rule(line, note)
        lines_of(@change.tenant_step == "drop" ? "Rules removed" : "Starting rules", [ line, note ].compact_blank.join(", "), counted: "rule")
      end

      # Another line of the row with this label.
      def lines_of(label, line, counted: nil)
        found = @rows.find { _1["label"] == label }
        unless found
          row(label, "", lines: [])
          found = @rows.last
        end
        found["lines"] << line
        written(line)
        found["value"] = counted ? "#{found['lines'].size} #{counted.pluralize(found['lines'].size)}" : found["lines"].size.to_s
      end
    end
  end
end
