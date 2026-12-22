module Runs
  class ChangeSummary
    # A tenant's creation and deletion, in its steps, and an emptied legacy tenant's deletion.
    module TenantRules
      private

      PORT_GROUP = %w[name host_system_id virtual_switch_name vlan_id].freeze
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

      # The tenant as the network project's plan took it, from the tenants file.
      def tenant_entry = @plans[Tenants::Roots::NETWORK]&.variable("tenants").to_h[@change.tenant_key].to_h

      def about_tenant_root
        label = Tenants::Roots.label(@change.root)
        gone("Tenant", label)
        effect("note", "It holds nothing")
      end

      def tenant?(action)
        key = Regexp.escape(@change.tenant_key.to_s)
        return port_group?(action) if action.address.match?(/\Avsphere_host_port_group\.tenant\["#{key}"\]\z/)
        return false unless action.address.match?(/\Amodule\.tenant\["#{key}"\]\./)

        case action.type
        when "opnsense_interfaces_vlan" then made_or_gone?(action, "description", "parent", "tag", "priority") { row("Network", "VLAN #{action.after('tag')}") }
        when "opnsense_kea_subnet" then address_range?(action)
        when FirewallRules::ALIAS then made_or_gone?(action, "name", "type", "content", "description")
        when FirewallRules::FILTER then (action.create? || action.delete?) && firewall?(action) { |_, line, note, _| starting_rule(line, note) }
        end
      end

      def port_group?(action)
        return false unless made_or_gone?(action, *PORT_GROUP)

        action.delete? || row("Port group", action.after("name"), note: "VLAN #{action.after('vlan_id')} on #{action.after('virtual_switch_name')}")
      end

      def address_range?(action)
        made_or_gone?(action, "subnet", "pools", "routers", "dns_servers", "description") do
          row("Address range", action.after("subnet"), note: "Gives out #{shown(action.after('pools'))}")
        end || (action.delete? && gone("Address range", action.before("subnet")))
      end

      # Created with only these settings, or deleted: false for a deletion whose own row the caller adds.
      def made_or_gone?(action, *known)
        return action.type != "opnsense_kea_subnet" if action.delete?
        return false unless action.create? && covers?(action, *known)

        yield if block_given?
        true
      end

      # A tenant's own rules, one line each in one row.
      def starting_rule(line, note)
        label = @change.tenant_step == "drop" ? "Rules removed" : "Starting rules"
        found = @rows.find { _1["label"] == label }
        unless found
          row(label, "", lines: [])
          found = @rows.last
        end
        found["lines"] << [ line, note ].compact_blank.join(", ")
        found["value"] = "#{found['lines'].size} #{'rule'.pluralize(found['lines'].size)}"
      end
    end
  end
end
