module Runs
  class ChangeSummary
    # A tenant's creation and deletion, in its steps, and an emptied legacy tenant's deletion.
    module TenantRules
      private

      POSTURES = { "public" => "Public", "protected" => "Protected", "private" => "Private" }.freeze

      def about_tenant
        @tenant = Tenants::Roots.label(@change.tenant_key)
        entry = tenant_entry
        case @change.tenant_step
        when "create"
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

      # The tenant as the network project's plan took it, from the tenants file: its first network's entry.
      def tenant_entry = @plans[Tenants::Roots::NETWORK]&.variable("tenants").to_h.find { |key, _| TenantRail.tenant_of(key) == @change.tenant_key }&.last.to_h

      def about_tenant_root
        label = Tenants::Roots.label(@change.root)
        gone("Tenant", label)
        effect("note", "It holds nothing")
      end

      def tenant?(action)
        key = TenantRail.key_pattern(@change.tenant_key.to_s)
        return port_group?(action) if action.address.match?(/\Avsphere_host_port_group\.tenant\["#{key}"\]\z/)
        return false unless action.address.match?(/\Amodule\.tenant\["#{key}"\]\./)

        case action.type
        when "opnsense_interfaces_vlan" then made_or_gone?(action) { row("Network", "VLAN #{say(action, :after, 'tag')}", note: "On #{say(action, :after, 'parent')}") }
        when "opnsense_kea_subnet" then address_range?(action)
        when FirewallRules::ALIAS then made_or_gone?(action) { read_through(action, :after) }
        when FirewallRules::FILTER then (action.create? || removing?(action)) && firewall?(action) { |_, line, note, _| starting_rule(line, note) }
        end
      end

      def port_group?(action)
        made_or_gone?(action) do
          row("Port group", say(action, :after, "name"), note: "VLAN #{say(action, :after, 'vlan_id')} on #{say(action, :after, 'virtual_switch_name')}")
        end
      end

      def address_range?(action)
        return removing?(action) && gone("Address range", action.before("subnet")) if action.delete?

        made_or_gone?(action) do
          row("Address range", say(action, :after, "subnet"), note: "Gives out #{say(action, :after, 'pools') { shown(_1) }}, #{told_clients(action)}")
        end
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
        return removing?(action) && part_of(action, "goes with the tenant") if action.delete?
        return false unless action.create?

        yield
        part_of(action, "the tenant's own, which its rows say")
      end

      def removing?(action) = action.delete? && %w[drop remove].include?(@change.tenant_step)

      # A tenant's own rules, one line each in one row.
      def starting_rule(line, note)
        label = @change.tenant_step == "drop" ? "Rules removed" : "Starting rules"
        found = @rows.find { _1["label"] == label }
        unless found
          row(label, "", lines: [])
          found = @rows.last
        end
        found["lines"] << [ line, note ].compact_blank.join(", ")
        written(found["lines"].last)
        found["value"] = "#{found['lines'].size} #{'rule'.pluralize(found['lines'].size)}"
      end
    end
  end
end
