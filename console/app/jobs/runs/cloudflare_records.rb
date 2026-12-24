module Runs
  # Asks Cloudflare, read only, whether a zone has a record of a name already: before a tunnel's new route
  # (Runs::TunnelWork), a new instance (Runs::ProposeJob) or an instance's new DNS name (Runs::RenameFiles) is pushed, and again
  # before each is merged. With the root's token, never through DNS, whose "no such name" would be remembered. The job has @credentials and @run.
  module CloudflareRecords
    CLOUDFLARE_API = "https://api.cloudflare.com/client/v4".freeze

    private

    # A requested instance's DNS name that Cloudflare has a record of already, made by hand or for something else: its apply
    # would create the instance and then fail on the record. Only the worker asks, and Cloudflare itself: the form never
    # looks a new name up in DNS, whose "no such name" a resolver may then remember after the record is made. Asked before
    # its pull request opens, when it is planned again and before it is merged.
    def refuse_recorded_name!(change, log, nothing: "nothing was pushed", again: "request the instance again")
      return unless change.kind == "request" && (values = change.files.first.to_h["write"])

      dns_name = Generated::InstanceFile.full_dns_name(values) or return
      if recorded_names(values.fetch("dns_zone"), [ dns_name ], nothing:, again:).any?
        way = change.pr_number ? "remove it there, then #{again}, or reject this change and choose another name" : "remove it there, or choose another name, then #{again}"
        raise Runs::Failure.new("refused", "#{dns_name} already has a DNS record in Cloudflare: #{way}. #{nothing.upcase_first}")
      end

      log.console("No DNS record in Cloudflare for #{dns_name}.")
    end

    # The names, of these full ones in the zone, that have a record.
    def recorded_names(zone_name, names, **words) = records_of(zone_name, names, **words).select { |_, records| records.any? }.keys

    # Each of the names with the records Cloudflare has of it. nothing: what wasn't done, and again: what to do once
    # Cloudflare answers, for a failure's words.
    def records_of(zone_name, names, nothing: "nothing was pushed", again: "try again")
      zones = Integrations::Cloudflare.zones
      raise Runs::Failure.new("refused", "Cloudflare hasn't passed its last test, so #{names.to_sentence} can't be looked up there: #{nothing}. Test it in Settings, Integrations, then #{again}") unless zones

      zone = zones.find { _1.name == zone_name }
      raise Runs::Failure.new("refused", "#{zone_name} isn't a zone the Cloudflare token can edit: #{nothing}") unless zone

      http = Integrations::Http.new(beat: -> { @run.beat! })
      names.index_with do |name|
        response = http.get("#{CLOUDFLARE_API}/zones/#{zone.id}/dns_records?name=#{CGI.escape(name)}", headers: { "Authorization" => "Bearer #{@credentials.fetch('cloudflare')}" })
        raise Runs::Failure.new("error", "Cloudflare didn't answer the record lookup for #{name} (HTTP #{response.status}): #{nothing}. Wait a moment, then #{again}") unless response.ok?

        Array(response.json["result"])
      end
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{e.message.delete_suffix('.')}: #{nothing}. Wait a moment, then #{again}")
    end
  end
end
