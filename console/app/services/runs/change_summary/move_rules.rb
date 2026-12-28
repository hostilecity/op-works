module Runs
  class ChangeSummary
    # A move between tenants: what its three plans do, each of which Runs::MoveCheck has already held to a move's rules.
    module MoveRules
      private

      def about_move
        row("Tenant", @change.target_label, was: @change.source_label)
        key = SshKey.deploy_of(@change.root)
        row("Deploy key", key.name, note: "Goes on #{@name} once it has moved") if key&.everywhere_at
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

      # The plan sets the record to the address the instance has now, and the move's step 4 to the one it gets
      # (Runs::MoveWork#dns), so what is always true is where it ends. What it held before isn't said, since no plan has
      # it: the import doesn't read it back, and the source's plan has only what its state last recorded. No row when
      # anything on the record is listed.
      def dns_record(action)
        address = action.after("content")
        return false unless own_address?(action, address)

        settled = action.changed.all? { PlanSettings.provider_only?(action.type, _1) || harmless?(action, _1) }
        row("DNS name", fqdn(action, :after), note: keeps_address?(address) ? "Points to #{address}" : "Points to its new address once it has moved") if settled
        true
      end

      # Whether a move's record, or a renamed instance's new one, is set to the address its guest reports in the same plan.
      def own_address?(action, address)
        return false unless %w[move rename].include?(@change.kind) && action.root == @change.root && own?(action, "cloudflare_record.this[0]") && address.present?

        vm = "module.#{@name}.vsphere_virtual_machine.this"
        change = @actions.find { _1.root == action.root && _1.address == vm }
        found = change ? { "default_ip_address" => change.before("default_ip_address"), "guest_ip_addresses" => change.before("guest_ip_addresses") } : plan_of(action).resources_of("vsphere_virtual_machine", side: "before")[vm].to_h
        address == GuestAddress.pick(found["default_ip_address"], found["guest_ip_addresses"])
      end

      # Its address changes, and it restarts to get it, unless it has one in the target's range already (as
      # Runs::MoveWork#guest decides).
      def new_address(action)
        range = @change.target_tenant&.cidr
        address = GuestAddress.pick(action.before("default_ip_address"), action.before("guest_ip_addresses"))
        return row("IP address", address, note: "Stays the same") if keeps_address?(address)

        row("IP address", range ? "a new one in #{range}" : "a new one", was: address)
        effect("warn", "#{@name} restarts")
      end

      def keeps_address?(address)
        range = @change.target_tenant&.cidr
        range.present? && address.present? && IPAddr.new(range).include?(address)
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
