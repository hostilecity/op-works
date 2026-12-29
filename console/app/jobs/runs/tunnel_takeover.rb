module Runs
  # Taking over the DNS record a tunnel's new route has already (TUNNEL-ROUTE-TAKEOVER, FR-6.8): one that points to another
  # tunnel, so its hostname moves here with no gap. And letting one go again.
  #
  # - Only a hostname's one record, a proxied CNAME to a tunnel, that nothing here manages: every other is refused as before
  #   (Runs::TunnelWork). What it was is kept on the change, for its page and the way back.
  # - It is looked at again before the merge and just before the apply. Terraform's import reads a record's target back as
  #   unset, so the plan can't say that it changed.
  # - cloudflared here serves the hostname first, and is connected (tunnel_ready.yml). Then the record moves, in place.
  # - A route removed later deletes its record only while it points here. One that points to another tunnel is let go.
  # - One deleted or made again in Cloudflare after the merge can't be moved by its import, which names it by ID: its route is
  #   removed, by a change that takes the stopped one's place (ServicesRequest#stopped_takeover), and added again.
  # - Until a merged one has moved, no other change is applied (takeover_moved_by) that would move the record too.
  module TunnelTakeover
    TARGET = /\A(?<id>\h{8}-\h{4}-\h{4}-\h{4}-\h{12})\.cfargotunnel\.com\z/
    # The record isn't as it was when the change was planned: it is planned again, never approved again as it is.
    class Changed < Runs::Failure
      def initialize(message) = super("refused", message, plan_again: true)
    end

    private

    # Before the change is written: the new hostnames' records, as Cloudflare has them. Kept on the change.
    def take_over!(change, workspace, found, log)
      taking = found.to_h do |host, records|
        why = takeover_refusal(change, workspace, host, records) and raise Runs::Failure.new("refused", why)

        [ host, takeover_of(host, records.first, change) ]
      end
      return if taking.empty? && change.takes_over.empty?

      # A propose run that stopped before its push may have found others.
      tunnel_values!(change, "takeovers" => change.tunnel_values["takeovers"].to_h.except(*change.takes_over.keys).merge(taking), "taking" => taking.keys)
      taking.each { |host, record| log.console("#{host}'s DNS record points to #{record['from']}. This change moves it here.") }
    end

    def takeover_of(host, record, change) = { "record" => "#{zone_id(change, host)}/#{record['id']}", "from" => record["content"] }

    def zone_id(change, host) = Integrations::Cloudflare.zones.find { _1.name == change.tunnel_zone(host) }.id

    def movable?(records) = records.one? && records.first["type"] == "CNAME" && records.first["proxied"] == true && TARGET.match?(records.first["content"].to_s)

    # Why the record can't be taken over, as a sentence, or nil.
    def takeover_refusal(change, workspace, host, records)
      return "#{host} already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first." unless movable?(records)

      id = TARGET.match(records.first["content"])[:id]
      if (read = TunnelRead.where("vm->>'tunnel_id' = ?", id).first)
        return "#{host} already points at #{read.name}'s tunnel. Remove its route there first." unless [ read.tenant, read.name ] == [ change.root, change.instance_name ]

        return "#{host} already has a DNS record that points at this tunnel. Remove it in Cloudflare first."
      end
      path = declared_in(workspace.join("repo"), host) and return "#{host}'s DNS record is managed in #{path}. Take it out there first."
    end

    # The Terraform file on main that names the hostname, or nil: in full, or as a record's short name in any zone it could be in. A
    # tunnel file as the console wrote it says which hostname each of its records is, so another zone's same short name isn't taken for it.
    def declared_in(repo, host)
      full = host.to_json
      own = %(resource "cloudflare_record" "#{Generated::TunnelFile.record_name(host)}")
      short = Integrations::Cloudflare.zones.map(&:name).select { host.end_with?(".#{_1}") }.map { host.delete_suffix(".#{_1}").to_json }
      repo.join("tf-config").glob("{projects,tenants}/**/*.tf").sort.reject(&:symlink?).find do |file|
        text = file.read
        next text.include?(full) || text.include?(own) if Generated::TunnelFile::PATH.match?(file.relative_path_from(repo).to_s) && Generated::Header.state(text) == :intact

        text.include?(full) || (short.any? { text.include?(_1) } && text.match?(/^\s*resource\s+"cloudflare_record"/))
      end&.relative_path_from(repo)
    end

    # The change planned again, on its pull request or on main: the records it takes over as they are now, which its page
    # then says. The import names one record, so another in its place can't be taken over by this change: unmerged, it ends.
    def look_again!(change)
      return if change.takes_over.empty?

      now = records_now(change, change.takes_over.keys, nothing: "nothing was changed")
      taken = change.takes_over.to_h do |host, was|
        records = now.fetch(host)
        next [ host, was ] if ours?(change, host, was, records)
        raise gone_record(change, host, records) unless movable?(records) && takeover_of(host, records.first, change)["record"] == was["record"]

        [ host, was.merge("from" => records.first["content"]) ]
      end
      tunnel_values!(change, "takeovers" => change.tunnel_values["takeovers"].merge(taken)) unless taken == change.takes_over
    end

    def gone_record(change, host, records)
      now = if records.empty? then "was deleted in Cloudflare" elsif movable?(records) then "was made again in Cloudflare" else "isn't one that this change can move any more" end
      return Runs::Failure.new("refused", "#{host}'s DNS record #{now}, so this change can't finish. Remove the route, then add it again") if change.merged?

      Runs::Final.new("refused", "#{host}'s DNS record #{now}, so this change can't go on: nothing was merged. Add the route again")
    end

    # Before the merge and just before the apply: each record is as the approval's page said, or here already, as an earlier
    # apply moved it.
    def refuse_changed_takeovers!(change, nothing:)
      return if change.takes_over.empty?

      now = records_now(change, change.takes_over.keys, nothing:)
      change.takes_over.each do |host, was|
        records = now.fetch(host)
        next if ours?(change, host, was, records)
        next if movable?(records) && takeover_of(host, records.first, change) == was

        raise Changed.new("#{host}'s DNS record changed in Cloudflare since this was planned: #{nothing}")
      end
    end

    # The records of the routes the change removes: each is deleted only while it points here. By where it points, not by its
    # ID, as Terraform makes one again that was deleted in Cloudflare. One that is gone is as it was decided.
    # One in a zone that the token can't edit any more can't be read or deleted: it is left as it is, which Terraform does unread.
    # first: decides it, for the file and the page; else holds the change to what was decided.
    def look_at_leaving!(change, nothing:, first: false)
      return if change.leaves_records.empty?

      unreached = change.leaves_records.keys.select { |host| first ? unreached?(change, host) : change.leaves_records.dig(host, "unreached") }
      now = records_now(change, change.leaves_records.keys - unreached, nothing:)
      found = change.leaves_records.to_h do |host, was|
        next [ host, was.except("here", "now").merge("kept" => true, "unreached" => true) ] if unreached.include?(host)

        records = now.fetch(host)
        kept = records.any? ? !points_here?(change, records) : was["kept"] == true
        [ host, was.except("here", "unreached").merge("kept" => kept, "now" => (records.first["content"] if kept && records.any?), "here" => (true if records.any? && !kept)).compact ]
      end
      return tunnel_values!(change, "leaving" => found) if first

      moved = found.find { |host, record| record["kept"] != change.leaves_records.dig(host, "kept") } or return
      raise Runs::Failure.new("refused", "#{moved.first}'s DNS record changed in Cloudflare since this was planned: #{nothing}. Reject the change, then remove the route again") unless change.merged?

      raise Changed.new("#{moved.first}'s DNS record points #{moved.last['kept'] ? 'to another tunnel' : 'here'} now, which isn't what was planned: #{nothing}. Put its target back in Cloudflare, then Plan again")
    end

    # Whether the route's zone is another than the tunnel's and not one of the token's now. A check that hasn't passed says nothing of it.
    def unreached?(change, host) = change.tunnel_values["zones"].to_h.key?(host) && Integrations::Cloudflare.zones&.none? { _1.name == change.tunnel_zone(host) }

    def records_now(change, hosts, nothing:) = zoned_records(change, hosts, nothing:)

    # Each of the hostnames with the records Cloudflare has of it, asked in its own zone.
    def zoned_records(change, hosts, **words) = hosts.group_by { change.tunnel_zone(_1) }.map { |zone, names| records_of(zone, names, **words) }.reduce({}, :merge).slice(*hosts)

    # Whether the record is the one taken over, and points at this tunnel by now.
    def ours?(change, host, was, records) = points_here?(change, records) && takeover_of(host, records.first, change)["record"] == was["record"]

    def points_here?(change, records) = records.one? && records.first["content"] == "#{own_tunnel_id(change)}.cfargotunnel.com"

    def own_tunnel_id(change)
      TunnelRead.find_by(tenant: change.root, name: change.instance_name)&.vm.to_h["tunnel_id"] or
        raise Runs::Failure.new("refused", "#{change.instance_name}'s tunnel hasn't been read yet, so the console can't tell its records: nothing was changed. Press Refresh on its Tunnel tab, then try again")
    end

    def tunnel_values!(change, values)
      change.update!(files: change.files.map { |file| file.key?("tunnel") ? file.merge("tunnel" => file["tunnel"].merge(values)) : file })
    end

    # Once Ansible has the new routes on the instance: cloudflared answers for them and is connected.
    def refuse_unready_tunnel!(change, log, workspace, host)
      steps.start(:check_tunnel)
      recap = playbook(log, workspace, host, {}, check: false, file: "tunnel_ready.yml", extra_vars: { "tunnel_ready_hostnames" => change.takes_over.keys })
      return if recap&.finished?

      raise Runs::Failure.new("check_failed", "#{change.instance_name}'s tunnel isn't connected with its new route, so no DNS record was moved: #{change.takes_over.keys.to_sentence} still " \
                                              "#{change.takes_over.one? ? 'points' : 'point'} where #{change.takes_over.one? ? 'it' : 'they'} did")
    end

    # Around Terraform's apply alone: a record it takes over may have moved before it stopped. The way back, whatever became
    # of it.
    def way_back(change)
      yield
    rescue Runs::Failure => e
      raise if change.takes_over.empty?

      raise Runs::Failure.new(e.reason, "#{e.message.delete_suffix('.')}. #{takeover_way_back(change)}", exit_status: e.exit_status)
    end

    def takeover_way_back(change)
      change.takes_over.map { |host, record| "#{host} may have moved here already: to send it back, set its target in Cloudflare to #{record['from']}." }.join(" ")
    end
  end
end
