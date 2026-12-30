module Runs
  class ChangeSummary
    # Services, which have no plan: what changes is main's services file against the approved commit's, whose bytes the
    # approval binds to, and what Ansible's check said. A request's are the ones its commit installs.
    module ServiceRules
      # before, after: the file's services, { role => inputs }; before is nil for a request. catalog: the commit's.
      # recaps: each check's (Runs::AnsibleWork::Recap), the services' last, nil for one with no result.
      Facts = Data.define(:before, :after, :catalog, :recaps)

      private

      def about_services
        return if @services.nil?
        return @services.after.each { |role, inputs| installs(role, inputs) } if @change.kind == "request"

        about_online if @change.online?
        (@services.before.keys | @services.after.keys).each do |role|
          was, now = @services.before[role], @services.after[role]
          now = without_online(now) if role == ServiceCatalog::TUNNEL
          next if was == now || (was.nil? && role == ServiceCatalog::TUNNEL && @change.online?)

          if was.nil? then installs(role, now)
          elsif now.nil? then removes(role, was)
          else edits(role, was, now)
          end
        end
        used_by_unsaid
        @change.moves_data? ? moved : checked
      end

      # What a move does (MOUNT-MOVE), from what its check found on the instance.
      def moved
        move = @change.data_move
        page = DataMovePage.new(@change, [])
        return effect("note", "PostgreSQL stays on #{page.to}. Nothing is copied, and nothing stops") if page.cancel?

        row([ page.data, (DataMovePage.size(page.bytes) if page.bytes) ].compact.join(", "), move["to"] || "System disk", was: move["from"] || "System disk")
        title = @services.catalog.fetch(move["service"]).title
        found = move["found"].to_h
        effect("note", "#{ActiveSupport::NumberHelper.number_to_human_size(found['bytes'])} is copied while #{title} runs") if found["bytes"]
        effect("warn", "#{[ title, *found['stops'] ].to_sentence} #{found['stops'].present? ? 'stop' : 'stops'} while the last changes are copied")
        effect("note", "It waits for #{found['waits_for'].to_sentence} to end first") if found["waits_for"].present?
        effect("note", "The old copy stays on #{MountMoveRequest.disk(move['from'])} until you remove it")
        effect("note", "The move to #{page.from} had ended by itself, so this one takes the data back") if move["cancels"]
        effect("warn", move["cancels"] ? "No backup is taken first" : "#{@name} has no backup") unless move["backup"]
      end

      # What main had before this change was merged, kept for its next check, when main has the change itself.
      def services_baseline = @change.kind == "services" && @services ? { "services_before" => @services.before } : {}

      def checked
        name = @name
        unless @services.recaps.all? { _1&.finished? }
          @read_log = true
          return effect("warn", "The check didn't finish. Read the log before approving.")
        end
        return if @change.online? # its rows say what goes on the tunnel's instance

        found = @services.recaps.sum(&:changed) # a removal's own checks count too
        effect("note", found.zero? ? "The check found nothing to change on #{name}" : "#{found} #{found == 1 ? 'thing' : 'things'} to change on #{name}")
      end

      def installs(role, inputs)
        entry = @services.catalog.fetch(role)
        shown = inputs.except("routes")
        shown = shown.except(ServiceCatalog::USED_BY.last) if role == ServiceCatalog::USED_BY.first
        row("Installs", entry.title, lines: shown.map { |key, value| input_line(entry, key, value) }.presence)
        used_by(inputs[ServiceCatalog::USED_BY.last]) if role == ServiceCatalog::USED_BY.first && PostgresUse.others?(role => inputs)
        Array(inputs["routes"]).each { row(_1["hostname"], route_words(_1)) }
      end

      def removes(role, inputs)
        entry = @services.catalog.fetch(role)
        gone("Service", entry.title) if entry.uninstalls?
        row("Service", "No longer managed", was: entry.title, note: "It stays on #{@name} and keeps running") unless entry.uninstalls?
        effect("warn", "Each runner finishes its job first") if entry.runner?
        Array(inputs["routes"]).each do |route|
          gone(route["hostname"], route_words(route))
          effect("warn", "#{route['hostname']} stops working")
        end
      end

      def edits(role, was, now)
        entry = @services.catalog.fetch(role)
        (was.keys | now.keys).each do |key|
          next if was[key] == now[key]
          next routes(Array(was[key]), Array(now[key])) if key == "routes"
          next used_by(now[key]) if [ role, key ] == ServiceCatalog::USED_BY
          next if entry.placements.key?(key) && @change.moves_data? # said as one, below
          next row(entry.placement_label(key), disk_words(now[key]), was: disk_words(was[key])) if entry.placements.key?(key)

          row("#{entry.title}: #{input_label(entry, key)}", input_words(now[key]), was: input_words(was[key]))
        end
      end

      # Any play of PostgreSQL's role opens or closes its port as main has it, which isn't always as it was last applied: by a change that
      # was merged and never finished, or an edit by hand. Then that is this change's doing, and it says so.
      def used_by_unsaid
        role, key = ServiceCatalog::USED_BY
        return if @services.after[role].nil? || @services.before.to_h[role].to_h[key] != @services.after[role].to_h[key]

        used_by(@services.after[role].to_h[key], unsaid: true) if PostgresUse.unsaid?(@change.root, @name, @services.after)
      end

      # Who uses PostgreSQL (POSTGRES-LISTEN): what is opened with it, or closed, and its restart. What its check would change is this.
      # unsaid: by a change that isn't of it, so who gets in is whoever main's rules let in.
      def used_by(value, unsaid: false)
        opened = @change.use_openings.map { PostgresUse.rail_words(_1["from"]) }
        if value == PostgresUse::OTHERS
          fronts = unsaid ? PostgresUse.new(instance: Instance.current.find_by!(tenant: @change.root, name: @name)).reached_from : [ @change.reach.to_h.dig("port", "front") ].compact
          row("PostgreSQL", "Apps on other instances can use it", note: "With its user and password, on #{PostgresUse::PORT}")
          fronts.each { row("Can reach it", PostgresUse.rail_words(_1), note: "Every instance on it") }
          row(fronts.any? ? "Also" : "Can reach it", "#{@name}'s own rail", note: "Instances beside it need no rule")
        else
          row("PostgreSQL", "Only apps on #{@name} can use it")
          opened.each { gone("Can reach it", _1) }
          port = @change.reach.to_h["port"] and gone("Exposed port", "#{port['name']}, #{port['ports'].map { |range| range.tr(':', '-') }.join(', ')}")
        end
        return if @services.before.to_h[ServiceCatalog::USED_BY.first].nil? # an install restarts nothing

        row("Restarts", "PostgreSQL on #{@name}", note: "Its apps lose their connection for some seconds")
      end

      def routes(was, now)
        was, now = [ was, now ].map { |routes| routes.to_h { [ _1["hostname"], _1 ] } }
        (was.keys | now.keys).each do |host|
          next if was[host] == now[host]

          if now[host] then row(host, route_words(now[host]), was: (route_words(was[host]) if was[host]))
          else
            gone(host, route_words(was[host]))
            left = @change.leaves_records[host].to_h
            kept = left["kept"] && !left["unreached"]
            effect("warn", "#{host} stops working") unless kept
            # Its takeover never moved it (TUNNEL-ROUTE-TAKEOVER): Terraform doesn't have it, so its plan says nothing of it.
            next if @actions.any? { Generated::TunnelFile.hostname_at(_1.address) == host }

            effect("note", "#{host}'s DNS record stays, as the Cloudflare token can't edit #{@change.tunnel_zone(host)}") if left["unreached"]
            effect("note", "#{host}'s DNS record still points to another tunnel and is left as it is") if kept
            effect("warn", "Its DNS record stays: remove it in Cloudflare") if left["here"]
          end
        end
      end

      def route_words(route) = "#{route['vm']}, port #{route['port']}#{" (#{route['scheme'].upcase})" if route['scheme'] == 'https'}"

      def disk_words(volume) = MountMoveRequest.disk(volume).delete_prefix("the ").upcase_first

      # A folder placed on a volume says so: "Data directory on volume data".
      def input_line(entry, key, value)
        entry.inputs.dig(key, "type") == "volume" ? "#{input_label(entry, key)} on volume #{value}" : "#{input_label(entry, key)}: #{input_words(value)}"
      end

      def input_label(entry, key) = entry.inputs.dig(key, "label") || key.humanize

      # A secret by its name only, which is all a services file holds.
      def input_words(value)
        case value
        when nil then "Not set"
        when Hash then value.key?("secret") ? "secret #{value['secret']}" : value.map { |key, inner| "#{key} #{inner}" }.join(", ")
        when Array then value.map { input_words(_1) }.join(", ")
        else value.to_s
        end
      end
    end
  end
end
