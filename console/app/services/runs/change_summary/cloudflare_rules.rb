module Runs
  class ChangeSummary
    # Cloudflare Access (an access_control or access_list change, or a retire's) and Cloudflare Tunnel (a services
    # change's, or a retire's).
    module CloudflareRules
      private

      POLICY = "cloudflare_zero_trust_access_policy".freeze
      APPLICATION = "cloudflare_zero_trust_access_application".freeze
      ACCESS = /\A(?<module>module\.access_control_[a-z0-9-]+)\.(?<type>cloudflare_zero_trust_access_(?:application|policy))\.(?<name>[a-z]+)\[(?:"(?<key>[^"]+)"|0)\]\z/

      # A hostname that loses a sign-in which isn't in Cloudflare: its plan deletes nothing, so nothing else would say it.
      def about_access_control
        deleted = @actions.select { _1.type == APPLICATION && _1.delete? }.map { _1.before("domain") }
        (AccessControl.taken_out(@change) - deleted).each do |host|
          @carries_on = true
          next row(host, "Still asks for a sign-in", note: "By an application in Cloudflare that the console doesn't manage") if @kept.include?(host)

          row(host, "No longer protected", note: "Its sign-in isn't in Cloudflare now", gone: true)
          effect("bad", "#{host} is open to anyone who can reach it")
        end
      end

      # An instance's Cloudflare Access: each hostname's application, each path that skips it, and the policies behind them.
      def access_control?(action)
        match = ACCESS.match(action.address) or return false
        return false if action.replace? || action.import?

        case [ match[:type], match[:name] ]
        when [ APPLICATION, "host" ] then protected_host?(action, match)
        when [ APPLICATION, "bypass" ] then bypass?(action)
        when [ POLICY, "allow" ] then allow_policy?(action, match[:key])
        when [ POLICY, "bypass" ] then bypass_policy?(action)
        end
      end

      def protected_host?(action, match)
        if action.delete?
          row(action.before("domain"), "No longer protected", was: "Protected", gone: true)
          return effect("bad", "#{action.before('domain')} is open to anyone who can reach it")
        end
        action.create? ? new_host(action, match) : changed_host(action, match)
      end

      def new_host(action, match)
        return online_sign_in(action, match) if online_host?(match[:key])

        list = allow_list(action, match, "after") or return false
        named_as_its_domain(action)
        tell(action, :after, "policies", "Allow list #{list}")
        row("Protected", say(action, :after, "domain"), note: "Allow list #{list}, signs in again after #{say(action, :after, 'session_duration') { session(_1) }}")
      end

      def changed_host(action, match)
        changed = action.changed.map(&:key)
        host = action.after("domain")
        both(action, "#{host} signs in again after", "session_duration") { session(_1) } if changed.include?("session_duration")
        return true unless changed.include?("policies")

        was, now = allow_list(action, match, "before"), allow_list(action, match, "after")
        return false unless was && now

        row("Who gets into #{host}", tell(action, :after, "policies", "Allow list #{now}"), was: tell(action, :before, "policies", "Allow list #{was}"))
      end

      # The console names each application as its domain, which the row says. Any other name is left unsaid, so listed.
      def named_as_its_domain(action) = action.after("name") == action.after("domain") && say(action, :after, "name")

      def session(value) = Generated::AccessControlFile::SESSIONS.fetch(value, value.to_s)

      # The one allow list an application's policies are of, by the policy's ID in the plan. One this plan creates has no
      # ID yet: only then is it the list the committed file names, when the plan creates that policy in the same module.
      # Two policies, or one the plan doesn't have, let in someone this can't say.
      def allow_list(action, match, side)
        policies = action.public_send(side, "policies")
        if policies.is_a?(Array) && policies.one? && policies.first.present?
          address, = plan_of(action).resources_of(POLICY, side:).find { |held, values| held.start_with?("#{match[:module]}.#{POLICY}.allow[") && values["id"] == policies.first }
          return address && address[/\["([^"]+)"\]\z/, 1]
        end
        return nil unless side == "after" && action.one_to_come?("policies")

        file = AccessControl.entries(@change).find { |path, _| match[:module] == "module.access_control_#{AccessControl.owner(path).last}" }
        list = Array(file&.last).find { _1["hostname"] == match[:key] }&.fetch("allow", nil)
        list if created_policy?("#{match[:module]}.#{POLICY}.allow[#{list.to_json}]")
      end

      def created_policy?(address) = @actions.any? { _1.address == address && _1.create? }

      # A path that skips sign-in. Removed with its hostname's own protection, it doesn't sign in afterwards: it stays
      # open, as the hostname's row says.
      def bypass?(action)
        domain = action.delete? ? action.before("domain") : action.after("domain")
        if action.delete?
          host = domain.to_s.split("/").first
          return part_of(action, "its hostname is open to anyone too") if @actions.any? { _1.type == APPLICATION && _1.delete? && _1.before("domain") == host }

          kept = plan_of(action).resources_of(APPLICATION).any? { |address, values| address.include?(".#{APPLICATION}.host[") && values["domain"] == host }
          return kept && row(domain, "Signs in", was: "Open to anyone")
        end
        return false unless action.create? && skips?(action)

        named_as_its_domain(action)
        tell(action, :after, "policies", "without signing in")
        row("Skips sign-in", say(action, :after, "domain"))
        effect("warn", "Anyone who can reach #{domain} gets in without signing in")
      end

      # Whether its one policy is its module's own that skips sign-in, made by this plan or already there.
      def skips?(action)
        own = "#{action.address[/\Amodule\.[^.]+/]}.#{POLICY}.bypass[0]"
        return created_policy?(own) if action.one_to_come?("policies")

        id = plan_of(action).resources_of(POLICY)[own].to_h["id"]
        id.present? && action.after("policies") == [ id ]
      end

      # An allow list's policy in an instance's module: made with the first hostname that uses the list, gone with the
      # last. Its addresses are the console's, hidden here; any other way in has no rule.
      def allow_policy?(action, list)
        return beside?(action) && part_of(action, "goes with the hostnames that used it") if action.delete?

        if action.create?
          through(action, "name")
          say(action, :after, "name") { _1 == "op-works: #{list}" ? (@change.online? ? list : "Allow list #{list}") : nil }
          return beside?(action) && part_of(action, "made for the hostnames whose rows name it")
        end
        action.changed.any? { _1.key == "include[].email" } && row("Allow list #{list}", "Its addresses change", note: "Which ones is #{PlanAction::HIDDEN}")
      end

      def bypass_policy?(action) = (action.create? || action.delete?) && beside?(action) && part_of(action, "goes with the paths that skip sign-in")

      # Whether the plan also changes something of this type in the same module: what has no row of its own is only part of
      # something that has one.
      def beside?(action, type = APPLICATION) = @actions.any? { _1.type == type && _1.address.start_with?(action.address[/\Amodule\.[^.]+\./]) }

      # An allow list's save: only its own policies' addresses, which the page shows from the console (the plan hides
      # them), and where they are used.
      def access_list?(action)
        match = ACCESS.match(action.address) or return false
        return false unless match[:type] == POLICY && match[:name] == "allow" && match[:key] == @change.access_list["name"] && action.update?

        true
      end

      TUNNEL_TYPE = "cloudflare_zero_trust_tunnel_cloudflared".freeze

      # A services change's Terraform: its instance's tunnel, its secret and its hostnames' records.
      def tunnel?(action)
        host = Generated::TunnelFile.hostname_at(action.address) and return taken_over?(action, host)
        return false unless action.address.start_with?("module.tunnel_#{@name}.")
        return tunnel_removed?(action) if action.delete?
        return tunnel_record?(action) if action.type == "cloudflare_record"
        return false unless action.create?
        return beside?(action, TUNNEL_TYPE) && part_of(action, "the tunnel's own secret") if action.address.end_with?(".random_bytes.secret")
        return false unless action.address.end_with?(".#{TUNNEL_TYPE}.this")

        through(action, "name")
        name = say(action, :after, "name")
        @change.online? ? part_of(action, "the Tunnel row says it") : row("New tunnel", name)
      end

      # A record that was there before its route (TUNNEL-ROUTE-TAKEOVER): moved here, put back here as any drifted one, left as
      # it is, or deleted. Terraform reads an imported record's target as unset, so what it was is the change's own word.
      def taken_over?(action, host)
        return let_go?(action, host) if action.forget? || action.delete?
        return points_again(action, host) if action.update? && !@change.takes_over.key?(host)
        return elsewhere?(action, host) if action.create? && !action.import?
        return false unless action.import? || action.update?

        from = @change.takes_over.fetch(host, nil) or return false
        tell(action, :before, "content", "Points to another tunnel")
        tell(action, :after, "content", "Points to this tunnel")
        row("#{host}'s DNS record", "Points to this tunnel", was: "Points to another tunnel", note: "It moves in place once this tunnel serves #{host}")
        effect("note", "To send #{host} back, set its target in Cloudflare to #{from['from']}")
        moves_console(host)
        true
      end

      # A new route's, in another zone than the tunnel's (TUNNEL-ZONES): the change says which, as the plan reads no zone but the tunnel's.
      def elsewhere?(action, host)
        zone = @change.tunnel_values.to_h.dig("zones", host) or return false
        return false unless [ action.after("zone_id"), "#{action.after('name')}.#{zone['name']}" ] == [ zone["id"], host ]

        %w[name zone_id].each do |setting|
          through(action, setting)
          tell(action, :after, setting, host)
        end
        routed?(host) ? part_of(action, "its service's row says where it goes") : row("New hostname", host)
      end

      # A retire's: the tunnel's records go with it, one that was there before too.
      def taken_over_retired?(action, host)
        return false unless action.delete?

        was_there = ServicesRequest.tunnel_on_main(@change.root, @name).to_h["takeovers"].to_h.key?(host)
        gone("Hostname", host, note: ("Its DNS record was there before this tunnel, and is deleted" if was_there))
        effect("warn", "#{host} stops working")
      end

      def let_go?(action, host)
        record = @change.leaves_records[host] or return false
        return row("#{host}'s DNS record", "Left as it is", note: "The Cloudflare token can't edit #{@change.tunnel_zone(host)}") if record["unreached"]
        return row("#{host}'s DNS record", "Left as it is", was: "Points to another tunnel", note: record["now"]) if action.forget?
        return routed?(host) ? part_of(action, "its route's row says that it goes") : gone("Hostname", host) unless record["from"]

        gone("#{host}'s DNS record", "Points to this tunnel", note: "It pointed to #{record['from']} before")
      end

      # The console's own address moves: what its operator sees, and what the console must trust first (TRUSTED_PROXIES).
      def moves_console(host)
        return unless host == ENV["APP_HOST"]

        effect("note", "This is the console's own address. If this page stops, the change still finishes by itself")
        address = Instance.current.find_by(tenant: @change.root, name: @name)&.ipv4
        trusted = Rails.configuration.action_dispatch.trusted_proxies or return
        return if address.present? && trusted.any? { _1.include?(address) }

        effect("warn", "The console doesn't trust #{@name}'s address yet: add it to TRUSTED_PROXIES and deploy first, or every visitor looks like #{@name}")
      end

      def tunnel_removed?(action)
        return false unless action.delete?

        case action.type
        when "random_bytes" then beside?(action, TUNNEL_TYPE) && part_of(action, "goes with the tunnel")
        when TUNNEL_TYPE
          gone("Tunnel", action.before("name"))
          effect("bad", "The tunnel is deleted in Cloudflare")
        when "cloudflare_record"
          host = action.before("name").presence or return false
          gone("Hostname", host) unless routed?(host)
          effect("warn", "#{host} stops working")
        end
      end

      def tunnel_record?(action)
        return false unless action.create? || action.update?

        host = action.after("name").to_s
        return points_again(action, host) if action.update?

        through(action, "name")
        through(action, "zone_id")
        fqdn(action, :after)
        routed?(host) ? part_of(action, "its service's row says where it goes") : row("New hostname", host)
      end

      # A record changed in Cloudflare, put back: where it pointed, and this tunnel only when that is the tunnel's own ID.
      def points_again(action, host)
        said = []
        said << both_words(action, "content") { |id, side| "Points at #{this_tunnel?(action, id) ? "this tunnel#{' again' if side == :after}" : id}" } if action.changed.any? { _1.key == "content" }
        said << both_words(action, "proxied") { _1 ? "through Cloudflare's proxy" : "not through Cloudflare's proxy" } if action.changed.any? { _1.key == "proxied" }
        return true if said.empty?

        was, now = said.transpose.map { |words| words.join(", ").upcase_first }
        row("#{host}'s DNS record", now, was:)
      end

      def both_words(action, *path) = [ :before, :after ].map { |side| say(action, side, *path) { yield _1, side } }

      # Whether the services' rows already say where the hostname goes, or that it goes.
      def routed?(host) = online_host?(host) || @rows.any? { _1["label"] == host }
    end
  end
end
