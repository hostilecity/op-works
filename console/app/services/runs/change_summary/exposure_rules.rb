module Runs
  class ChangeSummary
    # A port exposed to the rail in front, or closed again (RAILS-CREATE, ADR 0026 section 5): the port, and who reaches it. Said
    # from what the plan makes of it, each thing held to what the change records, so anything else is listed.
    module ExposureRules
      private

      def exposure?(action)
        return false unless own_access?(action)

        side = @change.exposure["operation"] == "expose" ? :after : :before
        return false unless action.actions == [ side == :after ? "create" : "delete" ]

        case action.address
        when /\.opnsense_firewall_filter\.openings\["(?<id>[^"]+)"\]\z/ then opening?(action, side, Regexp.last_match[:id])
        when /\.opnsense_firewall_alias\.(?:hosts|ports)\["/ then exposed_alias?(action, side)
        end
      end

      def opening?(action, side, id)
        opens = @change.exposure["opens"].find { _1["id"] == id } or return false
        rail = "#{Tenants::Roots.label(TenantRail.tenant_of(opens['from']))}'s #{opens['from'].split('/').last} rail"
        ports = ports(action.public_send(side, "filter", "destination", "port"), action, side)
        what = "#{protocol(action.public_send(side, 'filter', 'protocol'))} #{ports}"
        from = network(action.public_send(side, "filter", "source", "net"), action, side)
        return false unless from.start_with?("tenant #{TenantRail.label(opens['from'])} (") && tenant_on(Array(action.public_send(side, "interface", "interface")).first, action) == opens["from"]

        say(action, side, "interface", "interface") { rail }
        say(action, side, "filter", "source", "net") { rail }
        say(action, side, "filter", "action") { |found| rail if found == "pass" }
        say(action, side, "filter", "protocol") { |found| protocol(found) }
        say(action, side, "filter", "destination", "port") { ports }
        say(action, side, "filter", "destination", "net") { @change.exposure["vm"] }
        if side == :after
          row("Port", what, note: "#{@change.exposure['name']}, on #{@change.exposure['vm']}")
          row("Can reach it", rail, note: "Every instance on it, on #{ports}")
        else
          gone("Port", what, note: "#{@change.exposure['name']}, on #{@change.exposure['vm']}")
          effect("warn", "Nothing on #{rail} reaches it any more")
        end
      end

      # What the opening names: the instance by its DNS name, and the port. Said in its rows, when they are the change's own.
      def exposed_alias?(action, side)
        held = Array(action.public_send(side, "content")).map(&:to_s)
        known = action.address.include?(".hosts[") ? [ @change.exposure["host"] ] : @change.exposure["ports"]
        return false unless held.sort == known.sort && @change.exposure["opens"].any?

        through(action, "content")
        say(action, side, "content") { action.address.include?(".hosts[") ? @change.exposure["vm"] : known.map { _1.tr(":", "-") }.join(", ") }
        part_of(action, "what the opening names")
      end
    end
  end
end
