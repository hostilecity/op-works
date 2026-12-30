module Runs
  class ChangeSummary
    # An app put online (ONLINE-ONE-CHANGE; mockups online-approve*.html): where it answers, who may sign in, and through which tunnel,
    # each once. What its plans do for these is a part of them, and anything else that they do has its own row as in any change.
    module OnlineRules
      private

      def about_online
        said = @change.online
        row("Goes online", said["hostname"], note: "To #{said['instance']}, #{said['port']}#{' over HTTP' if said['scheme'] == 'http'}")
        about_sign_in(said["sign_in"])
        name = @services.after.dig(ServiceCatalog::TUNNEL, "tunnel_name")
        effect("note", "#{said['hostname']} asks for the sign-in on its other tunnel too, until it has moved") if said["sign_in"] && @change.takes_over.key?(said["hostname"])
        said["new_tunnel"] ? row("Tunnel", "A new one, on #{@name}", note: "Named #{name} in Cloudflare") : row("Tunnel", "#{name}, on #{@name}")
      end

      def about_sign_in(sign_in)
        unless sign_in
          row("Sign-in", "None")
          return effect("warn", "Anyone on the internet can open it.")
        end
        addresses = AccessAllowList.find_by(name: sign_in["allow"])&.addresses.to_a.size
        row("Sign-in", "By email, #{sign_in['allow']}", note: "#{addresses} #{'address'.pluralize(addresses)}, asked again after #{session(sign_in['session'])}")
      end

      # Its tunnel's inputs without the hostname that goes online, which about_online says.
      def without_online(inputs)
        return inputs if inputs.nil? || @change.online.nil?

        left = Array(inputs["routes"]).reject { _1["hostname"] == @change.online["hostname"] }
        inputs.except("routes").merge({ "routes" => left }.compact_blank)
      end

      def online_host?(host) = @change.online? && host == @change.online["hostname"]

      # The application in front of it, where it is as the page says: the hostname, its list and how long a sign-in lasts.
      def online_sign_in(action, match)
        return false unless action.create? && allow_list(action, match, "after") == @change.online.dig("sign_in", "allow")

        %w[name domain policies session_duration].each { through(action, _1) }
        say(action, :after, "name")
        say(action, :after, "domain")
        tell(action, :after, "policies", @change.online.dig("sign_in", "allow"))
        say(action, :after, "session_duration") { session(_1) }
        part_of(action, "the Sign-in row says it")
      end

      def services_plan?(action) = tunnel?(action) || (@change.signs_in? && access_control?(action))
    end
  end
end
