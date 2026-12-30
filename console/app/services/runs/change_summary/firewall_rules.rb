module Runs
  class ChangeSummary
    # OPNsense's rules, port forwards and aliases: an access change's, a tenant's, and a move's. A rule is said from what
    # it holds (its interface, networks and ports, each alias read to its addresses), never from its description.
    module FirewallRules
      private

      FILTER = "opnsense_firewall_filter".freeze
      FORWARD = "opnsense_firewall_nat_port_forward".freeze
      ALIAS = "opnsense_firewall_alias".freeze
      ACCESS_OBJECT = /\Amodule\.access_(?:tenant_)?[a-z0-9-]+\.opnsense_/

      def access?(action)
        return false unless own_access?(action)

        firewall?(action) { |label, line, note, was| row(label, line, note:, was:) }
      end

      # A migration's plan check lets it update descriptions alone, which are harmless; anything else is listed.
      def migrated?(action) = own_access?(action) && action.update?

      # In a module of the change's own access files: the one it writes, and any it deletes. Another tenant's rules are
      # from outside the request.
      def own_access?(action) = action.address.match?(ACCESS_OBJECT) && own_access_modules.include?(action.address[/\Amodule\.([^.]+)\./, 1])

      def own_access_modules
        tenant = @change.files.filter_map { _1.dig("tenant_access", "tenant") }.first
        [ @change.target_path, *@change.files.filter_map { _1["delete"] } ].map { File.basename(_1.to_s, ".tf") } + (tenant ? [ Generated::TenantAccessFile.module_name(tenant) ] : [])
      end

      def about_migration
        row("Rules", "Stay the same", note: "They move into one place")
      end

      # Yields each rule in words: what happens to it, the rule, its ports, and what it was.
      def firewall?(action, &)
        case action.type
        when FILTER then rule?(action, :filter_words, &)
        when FORWARD then rule?(action, :forward_words, &)
        when ALIAS then alias?(action, &)
        end
      end

      def rule?(action, words)
        return false unless action.create? || action.update? || action.delete?

        was = send(words, action, :before) unless action.create?
        now = send(words, action, :after) unless action.delete?
        if action.delete? then yield "Rule removed", was[0], was[1], nil
        elsif action.create? then yield now.last == "block" ? "New block" : "New rule", now[0], now[1], nil
        else rule_changes(action, was, now) { |*said| yield(*said) }
        end
        effect("warn", "What a removed rule allowed stops working") if was&.last == "pass" && (action.delete? || now.last == "block")
        true
      end

      # An update that changes only what a rule is called says so. One whose words are the same before and after has no
      # row, so what it changes is listed.
      def rule_changes(action, was, now)
        return yield("Rule changed", now.first(2).join(", "), nil, was.first(2).join(", ")) if was != now
        return unless action.changed.any? { _1.key == "description" }

        yield "Rule renamed", say(action, :after, "description"), now.first(2).join(", "), say(action, :before, "description")
      end

      # [who to whom, its ports, pass or block], and each setting's words, for vouched?.
      def filter_words(action, side)
        return vpn_words(action, side) if vpn_reaches(action, side)

        on = Array(action.public_send(side, "interface", "interface")).map { network_on(_1, action) }.to_sentence
        source = action.public_send(side, "filter", "source", "net")
        any = source.blank? || source == "any"
        from = say(action, side, "filter", "source", "net") { any ? from_anyone(on) : network(source, action, side) }
        arriving = say(action, side, "interface", "interface") { any || own_interface?(source, action, side) ? from : "arriving from #{on}" }
        line = "#{from} → #{destination(action, side)}"
        line = "Block #{line}" if action.public_send(side, "filter", "action") == "block"
        say(action, side, "filter", "action") { |found| %w[pass block].include?(found) ? line : nil }
        [ [ line, *(arriving unless arriving == from) ].join(", "), protocol_and_ports(action, side), action.public_send(side, "filter", "action") ]
      end

      # The instance that a rule lets every device on the VPN reach, or nil for any other rule.
      def vpn_reaches(action, side)
        vpn = vpn_interface(action)
        return unless vpn && action.public_send(side, "filter", "source", "net") == vpn && Array(action.public_send(side, "interface", "interface")) == [ vpn ]
        return unless action.public_send(side, "filter", "action") == "pass" && action.public_send(side, "filter", "destination", "invert") != true

        aliases(action, side)[action.public_send(side, "filter", "destination", "net")].to_h[:address].to_s[/\.opnsense_firewall_alias\.hosts\["([^"]+)"\]\z/, 1]
      end

      # The VPN's interface, by the plan's settings, or nil: also when it is another network's, which is then what a rule on it lets in.
      def vpn_interface(action)
        settings = plan_of(action)
        named = settings.variable("network_interfaces").to_h
        vpn = named[VpnNetwork::KEY].to_s[VpnNetwork::INTERFACE] or return
        vpn unless vpn == settings.variable("wan_interface") || named.except(VpnNetwork::KEY).value?(vpn) || tenant_on(vpn, action)
      end

      # "VPN can reach web-1 on 443", and by which name OPNsense finds web-1.
      def vpn_words(action, side)
        from = say(action, side, "filter", "source", "net") { VpnNetwork::LABEL }
        tell(action, side, "interface", "interface", from)
        to = say(action, side, "filter", "destination", "net") { vpn_reaches(action, side) }
        on = say(action, side, "filter", "destination", "port") { ports(_1, action, side) }
        line = "#{from} can reach #{to} on #{on}"
        tell(action, side, "filter", "action", line)
        host = aliases(action, side)[action.public_send(side, "filter", "destination", "net")][:content]
        [ line, [ *host, say(action, side, "filter", "protocol") { protocol(_1) } ].join(", "), "pass" ]
      end

      # Where a rule leads, or with the match inverted, where it doesn't. An inverted "anywhere" is left to be listed.
      def destination(action, side)
        words = network(action.public_send(side, "filter", "destination", "net"), action, side)
        inverted = action.public_send(side, "filter", "destination", "invert") == true
        return say(action, side, "filter", "destination", "net") { words } if inverted && words == "anywhere"

        words = "anywhere but #{words}" if inverted
        say(action, side, "filter", "destination", "net") { words }
        tell(action, side, "filter", "destination", "invert", words)
      end

      def from_anyone(on) = on == "the internet" ? on : "anything from #{on}"

      def protocol_and_ports(action, side)
        protocol = say(action, side, "filter", "protocol") { protocol(_1) }
        ports = say(action, side, "filter", "destination", "port") { ports(_1, action, side) }
        protocol.match?(/TCP|UDP/) || ports != "any port" ? "#{protocol} #{ports}" : protocol
      end

      # Whether the source says by itself which network the rule is on: a tenant's or a network's own.
      def own_interface?(source, action, side)
        on = Array(action.public_send(side, "interface", "interface"))
        return false unless on.one?
        return true if on.first == source

        tenant = aliases(action, side)[source].to_h[:address].to_s[/\Amodule\.tenant\["([^"]+)"\]/, 1]
        tenant.present? && tenant == tenant_on(on.first, action)
      end

      # A forward's own address is the WAN's; any other is said.
      def forward_words(action, side)
        on = Array(action.public_send(side, "interface"))
        wan = plan_of(action).variable("wan_interface")
        from = say(action, side, "interface") { from_anyone(on.map { network_on(_1, action) }.to_sentence) }
        own = on == [ wan ] && action.public_send(side, "destination", "net") == "#{wan}ip"
        to = say(action, side, "destination", "net") { own ? from : "to #{_1}" }
        target = say(action, side, "target", "ip") { network(_1, action, side) }
        line = "#{[ from, *(to unless own) ].join(', ')}, #{say(action, side, 'destination', 'port') { "port #{_1}" }} → #{target}, #{say(action, side, 'target', 'port') { "port #{_1}" }}"
        [ line, say(action, side, "protocol") { protocol(_1) }, "pass" ]
      end

      def protocol(value) = value == "any" ? "Everything" : value.to_s.upcase

      def ports(value, action, side)
        return "any port" if value.blank?

        held = aliases(action, side)[value]
        held ? held[:content].join(", ") : value.to_s
      end

      # A rule's source or destination in words: a tenant, an instance, an address, or an alias of the owner's by its name.
      def network(value, action, side)
        return "anywhere" if value.blank? || value == "any"

        held = aliases(action, side)[value] or return network_on(value, action)
        case held[:address]
        when /\Amodule\.tenant\["(?<tenant>[^"]+)"\]/ then "tenant #{TenantRail.label(Regexp.last_match[:tenant])} (#{held[:content].join(', ')})"
        when /\.opnsense_firewall_alias\.hosts\["(?<vm>[^"]+)"\]\z/, /\Amodule\.access_(?<vm>[a-z0-9-]+)\.opnsense_firewall_alias\.host\z/ then "#{Regexp.last_match[:vm]} (#{held[:content].join(', ')})"
        when /\Aopnsense_firewall_alias\.(?<kind>private|tenant)_networks\z/ then "the #{NETWORKS.fetch(Regexp.last_match[:kind])} (#{held[:content].join(', ')})"
        else held[:content].join(", ").presence || value.to_s
        end
      end

      # The network project's own aliases (RAILS-WALL).
      NETWORKS = { "private" => "private networks", "tenant" => "tenants' networks" }.freeze

      # One of OPNsense's interfaces, by what the network project's settings call it.
      def network_on(value, action)
        settings = plan_of(action)
        return "the internet" if value == settings.variable("wan_interface")

        return VpnNetwork::LABEL if value.present? && value == vpn_interface(action)

        name = settings.variable("network_interfaces").to_h.except(VpnNetwork::KEY).key(value) and return "the #{name} network"
        tenant = tenant_on(value, action)
        tenant ? "tenant #{TenantRail.label(tenant)}" : value.to_s
      end

      # The tenant an interface is of, by the plan's settings, or the console's for one whose network this plan removes.
      def tenant_on(value, action)
        tenant, = plan_of(action).variable("tenants").to_h.find { |_, entry| entry.to_h["interface"] == value }
        tenant || (value.present? && (TenantRail.joins("JOIN tenants ON tenants.id = tenant_rails.tenant_id").find_by(interface_identifier: value) || Tenant.networked.current.find_by(interface_identifier: value))&.key) || nil
      end

      # The aliases as they are before the plan or as it leaves them, by name: what a removed rule named may go with it.
      def aliases(action, side)
        (@aliases ||= {})[[ action.root, side ]] ||= plan_of(action).resources_of(ALIAS, side: side.to_s).to_h { |address, values| [ values["name"], { address:, content: Array(values["content"]).map(&:to_s) } ] }
      end

      # An alias made or removed with the rules that use it is read through them. Alone, or with other content, it changes
      # what the rules left alone let in, so it has a row.
      def alias?(action)
        return false unless action.create? || action.update? || action.delete?

        side = action.delete? ? :before : :after
        name = action.public_send(side, "name")
        if action.update?
          yield "#{alias_words(action, name)} changes", say(action, :after, "content") { shown(_1) }, nil, say(action, :before, "content") { shown(_1) } if action.changed.any? { _1.key == "content" }
          return true
        end
        if @actions.any? { [ FILTER, FORWARD ].include?(_1.type) && uses?(_1, name) }
          read_through(action, side)
          return part_of(action, "read through the rules that use it")
        end

        yield "#{alias_words(action, name)} #{action.create? ? 'added' : 'removed'}", say(action, side, "content") { shown(_1) }, nil, nil
        true
      end

      def read_through(action, side)
        through(action, "content")
        say(action, side, "content") { Array(_1).join(", ") }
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
