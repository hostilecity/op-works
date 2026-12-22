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
        when @change.source_root then action.forget? && action.address.start_with?("module.#{@name}.")
        else outbound?(action)
        end
      end

      def arrives?(action)
        return false unless action.actions == %w[update] || (action.import? && action.actions == %w[no-op])
        return covers?(action, "content", "value", "allow_overwrite") if own?(action, "cloudflare_record.this[0]")
        return false unless own?(action, "vsphere_virtual_machine.this") && covers?(action, "network_interface[].network_id")

        new_address(action)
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

        moved = action.replace? || action.create? || action.update?
        return false unless moved || action.delete?
        return false if moved && !(covers?(action, *FirewallRules::FILTER_KNOWN) && ordinary?(action))

        line = filter_words(action, moved ? "after" : "before")
        row(moved ? "Outbound rule moves" : "Outbound rule goes", line[0], note: [ line[1], ("#{@change.target_label} has it already" unless moved) ].compact_blank.join(", "))
      end
    end
  end
end
