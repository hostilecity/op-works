module Runs
  class ChangeSummary
    # A move between tenants: what its three plans do, each of which Runs::MoveCheck has already held to a move's rules.
    module MoveRules
      private

      def about_move
        row("Tenant", @change.target_label, was: @change.source_label)
      end

      def move?(action)
        case action.root
        when @change.root then arrives?(action)
        when @change.source_root then action.forget? && action.address.start_with?("module.#{@name}.") && part_of(action, "the target's root has it now")
        else outbound?(action)
        end
      end

      def arrives?(action)
        return false unless action.actions == %w[update] || (action.import? && action.actions == %w[no-op])
        return dns_record(action) if own?(action, "cloudflare_record.this[0]")
        return false unless own?(action, "vsphere_virtual_machine.this")

        network_moves(action)
        new_address(action)
      end

      # Null before on an import only means that it isn't read back. What the record really has is in the source's plan,
      # which forgets it, and what the apply sets is the address the guest has. The same: its name is kept, until the
      # move's own step gives it the new address. Not the same (a stale record, or one repointed by hand): the apply
      # repoints it, so both are said. No row when that can't be told, or anything else on the record is listed.
      def dns_record(action)
        content = action.changed.find { _1.key == "content" } or return true
        unless action.import? && content.before.nil?
          both(action, fqdn(action, :after), "content")
          return true
        end
        if kept_address?(action, content)
          row("DNS name", fqdn(action, :after), note: "Kept") if action.changed.all? { PlanSettings.provider_only?(action.type, _1) || harmless?(action, _1) }
        elsif (old = recorded_addresses(action)&.find { _1 != content.after })
          row(fqdn(action, :after), say(action, :after, "content"), was: tell(action, :before, "content", old))
        end
        true
      end

      # Whether an imported record has the address the plan sets: every place that says what it is agrees, and it is the
      # instance's own.
      def kept_address?(action, leaf)
        return false unless action.import? && leaf.before.nil? && leaf.after.present?

        recorded_addresses(action)&.all?(leaf.after) && leaf.after == own_address(action)
      end

      # What says where an imported record points now: the import's value, where it was read, and the source's record, as
      # it was found if it was changed since the last apply. nil when the source's plan doesn't forget it.
      def recorded_addresses(action)
        forgotten = @actions.find { _1.root == @change.source_root && _1.address == action.address && _1.forget? } or return nil
        drift = plan_of(forgotten).acted_on_drift.find { _1["address"] == action.address }
        found = drift ? PlanAction.new(drift, root: forgotten.root).after("content") : forgotten.before("content")
        return nil if found.blank? || found == PlanAction::HIDDEN

        [ action.before("value").presence, found ].compact
      end

      # The address the instance's guest reports in the same plan as its record.
      def own_address(action)
        address = "#{action.address[/\Amodule\.[^.]+/]}.vsphere_virtual_machine.this"
        change = @actions.find { _1.root == action.root && _1.address == address }
        vm = change ? { "default_ip_address" => change.before("default_ip_address"), "guest_ip_addresses" => change.before("guest_ip_addresses") } : plan_of(action).resources_of("vsphere_virtual_machine", side: "before")[address].to_h
        GuestAddress.pick(vm["default_ip_address"], vm["guest_ip_addresses"])
      end

      # Its address changes, and it restarts to get it, unless it has one in the target's range already (as
      # Runs::MoveWork#guest decides).
      def new_address(action)
        range = @change.target_tenant&.cidr
        address = GuestAddress.pick(action.before("default_ip_address"), action.before("guest_ip_addresses"))
        return row("IP address", address, note: "Stays the same") if range && address && IPAddr.new(range).include?(address)

        row("IP address", range ? "a new one in #{range}" : "a new one", was: address)
        effect("warn", "#{@name} restarts")
      end

      # Its outbound rules, by its own access file: each moves onto the target's interface, or goes when the target has it.
      def outbound?(action)
        return false unless action.type == FirewallRules::FILTER && action.address.start_with?("module.access_#{@name}.#{FirewallRules::FILTER}.egress[")

        goes = action.delete?
        return false unless goes || action.create? || action.update? || action.replace?

        was = filter_words(action, :before) unless action.create?
        now = filter_words(action, :after) unless goes
        return row("Outbound rule goes", was[0], note: "#{was[1]}, #{@change.target_label} has it already") if goes

        row("Outbound rule moves", now.first(2).join(", "), was: (was.first(2).join(", ") if was))
      end
    end
  end
end
