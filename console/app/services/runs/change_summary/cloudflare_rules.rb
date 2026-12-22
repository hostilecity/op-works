module Runs
  class ChangeSummary
    # Cloudflare Access (an access_control or access_list change, or a retire's) and Cloudflare Tunnel (a services
    # change's, or a retire's).
    module CloudflareRules
      private

      APP = %w[account_id name domain type session_duration allowed_idps auto_redirect_to_identity policies].freeze
      POLICY = "cloudflare_zero_trust_access_policy".freeze
      APPLICATION = "cloudflare_zero_trust_access_application".freeze
      ACCESS = /\A(?<module>module\.access_control_[a-z0-9-]+)\.(?<type>cloudflare_zero_trust_access_(?:application|policy))\.(?<name>[a-z]+)\[(?:"(?<key>[^"]+)"|0)\]\z/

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
        return false unless covers?(action, *APP) && action.after("type") == "self_hosted" && action.after("name") == action.after("domain")

        action.create? ? new_host(action, match) : changed_host(action, match)
      end

      def new_host(action, match)
        list = allow_list(action, match, "after") or return false
        row("Protected", action.after("domain"), note: "Allow list #{list}, signs in again after #{session(action.after('session_duration'))}")
      end

      def changed_host(action, match)
        changed = action.changed.map(&:key) & (APP - %w[account_id])
        return false unless (changed - %w[session_duration policies]).empty?

        host = action.after("domain")
        row("#{host} signs in again after", session(action.after("session_duration")), was: session(action.before("session_duration"))) if changed.include?("session_duration")
        return true unless changed.include?("policies")

        was, now = allow_list(action, match, "before"), allow_list(action, match, "after")
        was && now ? row("Who gets into #{host}", "Allow list #{now}", was: "Allow list #{was}") : false
      end

      def session(value) = Generated::AccessControlFile::SESSIONS.fetch(value, value.to_s)

      # The one allow list an application's policy is of, by the policy's ID in the plan. A policy the plan creates has no
      # ID yet: then the list the committed file names, when the plan leaves a policy of that name in the same module.
      def allow_list(action, match, side)
        policies = action.public_send(side, "policies")
        held = plan_of(action).resources_of(POLICY).select { |address, _| address.start_with?("#{match[:module]}.#{POLICY}.allow[") }
        if policies.is_a?(Array) && policies.one? && policies.first.present?
          address, = held.find { |_, values| values["id"] == policies.first }
          return address && address[/\["([^"]+)"\]\z/, 1]
        end
        return nil if side == "before"

        file = AccessControl.entries(@change).find { |path, _| match[:module] == "module.access_control_#{AccessControl.owner(path).last}" }
        list = Array(file&.last).find { _1["hostname"] == match[:key] }&.fetch("allow", nil)
        list if held.key?("#{match[:module]}.#{POLICY}.allow[\"#{list}\"]")
      end

      def bypass?(action)
        if action.delete?
          return row(action.before("domain"), "Signs in", was: "Open to anyone")
        end
        return false unless action.create? && covers?(action, *APP) && action.after("type") == "self_hosted" && action.after("name") == action.after("domain")

        row("Skips sign-in", action.after("domain"))
        effect("warn", "Anyone who can reach #{action.after('domain')} gets in without signing in")
      end

      # An allow list's policy in an instance's module: made with the first hostname that uses the list, gone with the
      # last. Its addresses are the console's, hidden here; any other way in has no rule.
      def allow_policy?(action, list)
        return beside?(action, APPLICATION) if action.delete?
        return false unless covers?(action, "account_id", "name", "decision", "include[].email") && action.after("decision") == "allow" && action.after("name") == "op-works: #{list}"
        return beside?(action, APPLICATION) if action.create?

        action.changed.map(&:key) == [ "include[].email" ] && row("Allow list #{list}", "Its addresses change", note: @change.access_list ? nil : "Which ones is #{PlanAction::HIDDEN}")
      end

      def bypass_policy?(action)
        return beside?(action, APPLICATION) if action.delete?

        action.create? && beside?(action, APPLICATION) && covers?(action, "account_id", "name", "decision", "include[].everyone") && action.after("decision") == "bypass"
      end

      # Whether the plan also changes something of this type in the same module: what has no row of its own is only part of
      # something that has one.
      def beside?(action, type) = @actions.any? { _1.type == type && _1.address.start_with?(action.address[/\Amodule\.[^.]+\./]) }

      # An allow list's save: only its own policies' addresses, which the page shows from the console (the plan hides
      # them), and where they are used.
      def access_list?(action)
        match = ACCESS.match(action.address) or return false
        return false unless match[:type] == POLICY && match[:name] == "allow" && match[:key] == @change.access_list["name"] && action.update?

        action.changed.map(&:key) == [ "include[].email" ]
      end

      TUNNEL_TYPE = "cloudflare_zero_trust_tunnel_cloudflared".freeze

      # A services change's Terraform: its instance's tunnel, its secret and its hostnames' records.
      def tunnel?(action)
        return false unless action.address.start_with?("module.tunnel_#{@name}.")
        return tunnel_removed?(action) if action.delete?
        return action.create? && beside?(action, TUNNEL_TYPE) && covers?(action, "length") if action.address.end_with?(".random_bytes.secret")
        return tunnel_record?(action) if action.type == "cloudflare_record"
        return false unless action.create? && action.address.end_with?(".#{TUNNEL_TYPE}.this") && covers?(action, "account_id", "name", "secret", "config_src")

        row("New tunnel", action.after("name"))
      end

      def tunnel_removed?(action)
        return false unless action.delete?

        case action.type
        when "random_bytes" then beside?(action, TUNNEL_TYPE)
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
        return false unless (action.create? || action.update?) && covers?(action, *InstanceRules::RECORD, "proxied") && action.after("type") == "CNAME" && action.after("proxied") == true

        host = action.after("name")
        action.update? ? row("#{host}'s DNS record", "Points at this tunnel again", was: "Changed in Cloudflare") : (routed?(host) || row("New hostname", host))
      end

      # Whether the services' rows already say where the hostname goes, or that it goes.
      def routed?(host) = @rows.any? { _1["label"] == host }
    end
  end
end
