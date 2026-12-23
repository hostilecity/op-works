module Runs
  class ChangeSummary
    # An instance's rename (INSTANCE-RENAME): what its plans do, each of which Runs::RenameCheck has already held to a
    # rename's rules. Its rows are its name and its DNS name, before and after, whatever is left of it to apply.
    module RenameRules
      private

      def about_rename
        row("Name", @name, was: @change.renamed_from) if @change.name_changes?
        row("DNS name", @change.dns_to, was: @change.dns_from) if @change.dns_changes?
      end

      def rename?(action)
        return part_of(action, "its rules and aliases name it, as its rows say") if own_rules?(action)
        return dns_name_changes?(action) if own?(action, "cloudflare_record.this[0]")
        return false unless own?(action, "vsphere_virtual_machine.this") && action.update? && @change.name_changes?

        %i[before after].each { say(action, _1, "name") }
        written(@change.renamed_from, @name) # as its row has them: a plan with another name is listed
      end

      # The record replaced, or made when an earlier try deleted the old one. What follows the DNS name is interrupted.
      def dns_name_changes?(action)
        return false unless @change.dns_changes? && (action.replace? || action.create?)

        fqdn(action, :after)
        return written(@change.dns_to) if action.create?

        fqdn(action, :before)
        written(@change.dns_from, @change.dns_to)
        effect("warn", "#{@change.dns_from} stops working right away")
        interrupted = RenameRequest.interrupts(@change.rename_hostnames, rules: @change.renames_rules?, name: @change.renamed_from)
        effect("warn", interrupted) if interrupted
        true
      end

      # In the network project, one of the access files the change writes.
      def own_rules?(action)
        return false unless action.root == Tenants::Roots::NETWORK && action.update?

        @change.files.filter_map { _1.dig("tenant_access", "tenant") }.any? { action.address.start_with?("module.#{Generated::TenantAccessFile.module_name(_1)}.") }
      end

      # A setting of its rules or aliases that names it: the same once the old names are the new ones. Its alias names hold
      # the instance's name with underscores.
      def renamed?(action, leaf)
        return false unless @change.kind == "rename" && !leaf.hidden && !leaf.unknown && own_rules?(action)

        names = { @change.dns_from => @change.dns_to }
        @change.files.filter_map { _1.dig("tenant_access", "state") }.each { names.merge!(alias_names(_1)) }
        Array(leaf.before).map { names[_1] } == Array(leaf.after)
      end

      # Each of its aliases in a tenant's file, by its old name.
      def alias_names(state)
        file = Generated::TenantAccessFile
        ports = state.dig("vms", @name, "ports").to_h.keys.map { [ :port_alias, _1 ] }
        targets = state["rules"].flat_map { |rule| rule["targets"].map { [ :source_alias, _1["id"] ] } }
        [ [ :host_alias ], *ports, *targets ].to_h { |kind, *of| [ @change.renamed_from, @name ].map { file.public_send(kind, _1, *of) } }
      end

      # Its address's and its tunnel credential's, each from the old name to the new.
      def renamed_output?(name, actions)
        { @change.renamed_from => %w[delete], @name => %w[create] }.any? { |of, action| [ "#{of}-ipv4", "tunnel_#{of}_credential" ].include?(name) && actions == action }
      end
    end
  end
end
