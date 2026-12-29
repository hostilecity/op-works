module Runs
  class ChangeSummary
    # A move between a tenant's rails (RAILS-MOVE; mockup rails-move-approve.html): where it goes, and what closes, stays and opens,
    # as the change records it. Runs::RailMoveCheck has held both plans to that; each of their settings is still looked for in what
    # the rows say, and one that isn't there is listed.
    module RailMoveRules
      private

      def about_rail_move
        facts = @change.rail_move
        row("Rail", facts["to"].capitalize, note: "From #{facts['from'].capitalize}, in #{@change.target_tenant&.name}")
        cidr = @change.target_rail&.cidr
        row("Address", cidr ? "A new one in #{cidr}" : "A new one", note: "#{"From #{facts['address']}. " if facts['address'].present?}Its name stays")
        { "closes" => "Closes", "keeps" => "Stays open", "opens" => "Opens" }.each do |key, label|
          first, *rest = facts[key].map { _1.delete_suffix(".") }
          row(label, first, lines: rest.presence) if first
        end
        effect("warn", "#{@name} restarts once, and connections to it may fail for some minutes")
      end

      def rail_move?(action)
        return moved_rule?(action) if action.root == Tenants::Roots::NETWORK
        return false unless action.actions == %w[update]
        return dns_record(action) if own?(action, "cloudflare_record.this[0]")

        own?(action, "vsphere_virtual_machine.this") && moved_card?(action)
      end

      # Its card, from the port group of the one rail to the other's, by the names that the plan looked up.
      def moved_card?(action)
        groups = plan_of(action).resources_of("vsphere_network", data: true).values.to_h { _1.values_at("id", "name") }
        rails = { before: @change.rail_from, after: @change.rail_to }
        return false unless rails.all? { |side, posture| groups[action.public_send(side, *InstanceRules::CARD, "network_id")] == @change.target_tenant&.rail_for(posture)&.interface_name }

        through(action, *InstanceRules::CARD, "network_id")
        rails.each { |side, posture| tell(action, side, *InstanceRules::CARD, "network_id", posture.capitalize) }
        part_of(action, "the Rail row says it")
      end

      # A rule that goes, or comes, with the names it is made of: each in the line that the approval has for it.
      def moved_rule?(action)
        return part_of(action, "one of Closes") if action.delete? && @change.closing_rules.any? { ReachWork::ReachRule.new(_1, {}).ends?(action.planned) }

        rule = @change.opening_rules.find { ReachWork::ReachRule.new(_1, @change.tenant_access_for(_1["tenant"])).makes?(action.planned) } or return false
        ports, from = RailMoveEffects.numbers(rule["ports"], rule["protocol"]), rule["opening"] ? TenantRail.by_key(rule["from"])&.label : @change.rail_to.capitalize
        words = if action.type == FirewallRules::ALIAS then { %w[content] => action.address.include?(".hosts[") ? rule["to"] : ports }
        else
          { %w[interface interface] => from, %w[filter source net] => from, %w[filter action] => rule["opening"] ? "reaches" : "reach",
            %w[filter protocol] => ports, %w[filter destination net] => rule["to"], %w[filter destination port] => ports }
        end
        words.each do |path, said|
          through(action, *path)
          tell(action, :after, *path, said.to_s)
        end
        part_of(action, "one of Opens")
      end
    end
  end
end
