module Runs
  class ChangeSummary
    # OPNsense's rules, port forwards and aliases: an access change's, a tenant's, and a move's. A rule is said from what
    # it holds (its interface, networks and ports, each alias read to its addresses), never from its description.
    module FirewallRules
      private

      FILTER = "opnsense_firewall_filter".freeze
      FORWARD = "opnsense_firewall_nat_port_forward".freeze
      ALIAS = "opnsense_firewall_alias".freeze
      FILTER_SHOWN = %w[interface.interface filter.action filter.protocol filter.source.net filter.destination.net filter.destination.port].freeze
      FILTER_KNOWN = [ *FILTER_SHOWN, "description", "sequence", "filter.quick", "filter.direction" ].freeze
      FORWARD_SHOWN = %w[interface protocol destination.net destination.port target.ip target.port].freeze
      FORWARD_KNOWN = [ *FORWARD_SHOWN, "description", "sequence" ].freeze
      ACCESS_OBJECT = /\Amodule\.access_(?:tenant_)?[a-z0-9-]+\.opnsense_/

      def access?(action)
        return false unless action.address.match?(ACCESS_OBJECT)

        firewall?(action) { |label, line, note, was| row(label, line, note:, was:) }
      end

      # A migration's plan check lets it update descriptions alone.
      def migrated?(action) = action.address.match?(ACCESS_OBJECT) && action.update? && covers?(action, "description")

      def about_migration
        row("Rules", "Stay the same", note: "They move into one place")
      end

      # Yields each rule in words: what happens to it, the rule, and its ports.
      def firewall?(action, &)
        case action.type
        when FILTER then rule?(action, FILTER_KNOWN, FILTER_SHOWN, :filter_words, &)
        when FORWARD then rule?(action, FORWARD_KNOWN, FORWARD_SHOWN, :forward_words, &)
        when ALIAS then alias?(action, &)
        end
      end

      def rule?(action, known, shown, words)
        return false unless action.create? || action.update? || action.delete?
        return false unless action.delete? || (covers?(action, *known) && ordinary?(action))

        was = send(words, action, "before") unless action.create?
        now = send(words, action, "after") unless action.delete?
        if action.delete?
          effect("warn", "What a removed rule allowed stops working") if was.last == "pass"
          yield "Rule removed", was[0], was[1], nil
        elsif action.create? then yield now.last == "pass" ? "New rule" : "New block", now[0], now[1], nil
        else
          # An update that changes only what a rule is called or its place among this console's own says so.
          changed = action.changed.map(&:key)
          return false if changed.include?("sequence")

          return yield("Rule renamed", now[0], now[1], nil) if (changed & shown).empty?

          yield "Rule changed", now.first(2).compact.join(", "), nil, was.first(2).compact.join(", ")
        end
        true
      end

      # A rule as the console makes them: matching at once, on traffic coming in.
      def ordinary?(action)
        return true if action.type == FORWARD

        action.after("filter", "direction") == "in" && action.after("filter", "quick") != false && %w[pass block].include?(action.after("filter", "action"))
      end

      # [who to whom, its ports, pass or block].
      def filter_words(action, side)
        read = ->(*path) { action.public_send(side, *path) }
        on = Array(read.("interface", "interface"))
        source = read.("filter", "source", "net")
        from = source.blank? || source == "any" ? on.map { network_on(_1, action) }.to_sentence : network(source, action)
        to = network(read.("filter", "destination", "net"), action)
        ports = [ protocol(read.("filter", "protocol")), ports(read.("filter", "destination", "port"), action) ].compact.join(" ")
        block = read.("filter", "action") == "block"
        [ "#{'Block ' if block}#{from} → #{to}", ports, read.("filter", "action") ]
      end

      def forward_words(action, side)
        read = ->(*path) { action.public_send(side, *path) }
        from = Array(read.("interface")).map { network_on(_1, action) }.to_sentence
        [ "#{from}, port #{read.('destination', 'port')} → #{network(read.('target', 'ip'), action)}, port #{read.('target', 'port')}", protocol(read.("protocol")), "pass" ]
      end

      def protocol(value) = value == "any" ? "Everything" : value.to_s.upcase

      def ports(value, action)
        return nil if value.blank?

        held = aliases(action)[value]
        held ? held[:content].join(", ") : value.to_s
      end

      # A rule's source or destination in words: a tenant, an instance, an address, or an alias of the owner's by its name.
      def network(value, action)
        return "anywhere" if value.blank? || value == "any"

        held = aliases(action)[value] or return network_on(value, action)
        case held[:address]
        when /\Amodule\.tenant\["(?<tenant>[^"]+)"\]/ then "tenant #{Regexp.last_match[:tenant]} (#{held[:content].join(', ')})"
        when /\.opnsense_firewall_alias\.hosts\["(?<vm>[^"]+)"\]\z/, /\Amodule\.access_(?<vm>[a-z0-9-]+)\.opnsense_firewall_alias\.host\z/ then "#{Regexp.last_match[:vm]} (#{held[:content].join(', ')})"
        else held[:content].join(", ")
        end
      end

      # One of OPNsense's interfaces, by what the network project's settings call it.
      def network_on(value, action)
        settings = plan_of(action)
        return "the internet" if value == settings.variable("wan_interface")

        name = settings.variable("network_interfaces").to_h.key(value) and return "the #{name} network"
        tenant, = settings.variable("tenants").to_h.find { |_, entry| entry.to_h["interface"] == value }
        tenant ? "tenant #{tenant}" : value.to_s
      end

      # The aliases this plan leaves or finds, by name.
      def aliases(action)
        (@aliases ||= {})[action.root] ||= plan_of(action).resources_of(ALIAS).to_h { |address, values| [ values["name"], { address:, content: Array(values["content"]).map(&:to_s) } ] }
      end

      # An alias made or removed with the rules that use it is read through them. Alone, or with other content, it changes
      # what the rules left alone let in, so it has a row.
      def alias?(action)
        return false if action.replace? || action.import? || action.forget?
        return false unless action.delete? || covers?(action, "name", "type", "content", "description")

        name = action.delete? ? action.before("name") : action.after("name")
        if action.update?
          return false if action.changed.any? { %w[name type].include?(_1.key) }
          return true if action.changed.none? { _1.key == "content" }

          yield "#{alias_words(action, name)} changes", shown(action.after("content")), nil, shown(action.before("content"))
          return true
        end
        return true if @actions.any? { [ FILTER, FORWARD ].include?(_1.type) && uses?(_1, name) }

        yield "#{alias_words(action, name)} #{action.create? ? 'added' : 'removed'}", shown(action.public_send(action.create? ? :after : :before, "content")), nil, nil
        true
      end

      def alias_words(action, name)
        case action.address
        when /\.ports\["(?<vm>[^"\/]+)\/(?<port>[^"]+)"\]\z/ then "Port #{Regexp.last_match[:port]} on #{Regexp.last_match[:vm]}"
        when /\.hosts\["(?<vm>[^"]+)"\]\z/ then "#{Regexp.last_match[:vm]}'s address"
        else name.to_s
        end
      end

      def uses?(rule, name)
        paths = rule.type == FILTER ? [ %w[filter source net], %w[filter destination net], %w[filter destination port] ] : [ %w[target ip] ]
        %w[before after].any? { |side| paths.any? { rule.public_send(side, *_1) == name } }
      end
    end
  end
end
