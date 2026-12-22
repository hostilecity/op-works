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

      # Imported, its address isn't read back (null before), and the plan sets the one the instance has now, so nothing
      # changes until the move updates it. With any other address there is no row, and it is listed.
      def dns_record(action)
        content = action.changed.find { _1.key == "content" } or return true
        return row("DNS name", fqdn(action, :after), note: "Kept") if same_address_imported?(action, content)

        both(action, fqdn(action, :after), "content") unless content.before.nil?
        true
      end

      # Whether an imported record's address is the instance's own in the same plan, as its guest reports it.
      def same_address_imported?(action, leaf)
        return false unless action.import? && leaf.before.nil? && leaf.after.present?

        address = "#{action.address[/\Amodule\.[^.]+/]}.vsphere_virtual_machine.this"
        change = @actions.find { _1.root == action.root && _1.address == address }
        vm = change ? { "default_ip_address" => change.before("default_ip_address"), "guest_ip_addresses" => change.before("guest_ip_addresses") } : plan_of(action).resources_of("vsphere_virtual_machine", side: "before")[address].to_h
        leaf.after == GuestAddress.pick(vm["default_ip_address"], vm["guest_ip_addresses"])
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
