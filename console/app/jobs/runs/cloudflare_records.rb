module Runs
  # Asks Cloudflare, read only, whether a zone has a record of a name already: before a tunnel's new route
  # (Runs::TunnelWork), a new instance (Runs::ProposeJob) or an instance's new DNS name (Runs::RenameFiles) is pushed, and
  # again before a rename is merged. With the root's token, never through DNS, whose "no such name" would be remembered. The job has @credentials and @run.
  module CloudflareRecords
    CLOUDFLARE_API = "https://api.cloudflare.com/client/v4".freeze

    private

    # The names, of these full ones in the zone, that have a record. nothing: what wasn't done, and again: what to do once
    # Cloudflare answers, for a failure's words.
    def recorded_names(zone_name, names, nothing: "nothing was pushed", again: "try again")
      zones = Integrations::Cloudflare.zones
      raise Runs::Failure.new("refused", "Cloudflare hasn't passed its last test, so #{names.to_sentence} can't be looked up there: #{nothing}. Test it in Settings, Integrations, then #{again}") unless zones

      zone = zones.find { _1.name == zone_name }
      raise Runs::Failure.new("refused", "#{zone_name} isn't a zone the Cloudflare token can edit: #{nothing}") unless zone

      http = Integrations::Http.new(beat: -> { @run.beat! })
      names.select do |name|
        response = http.get("#{CLOUDFLARE_API}/zones/#{zone.id}/dns_records?name=#{CGI.escape(name)}", headers: { "Authorization" => "Bearer #{@credentials.fetch('cloudflare')}" })
        raise Runs::Failure.new("error", "Cloudflare didn't answer the record lookup for #{name} (HTTP #{response.status}): #{nothing}. Wait a moment, then #{again}") unless response.ok?

        Array(response.json["result"]).any?
      end
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{e.message.delete_suffix('.')}: #{nothing}. Wait a moment, then #{again}")
    end
  end
end
