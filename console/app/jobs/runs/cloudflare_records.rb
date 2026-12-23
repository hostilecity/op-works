module Runs
  # Asks Cloudflare, read only, whether a zone has a record of a name already: before a tunnel's new route
  # (Runs::TunnelWork), a new instance (Runs::ProposeJob) or an instance's new DNS name (Runs::RenameFiles) is pushed, and again
  # before a request or a rename is merged. With the root's token, never through DNS, whose "no such name" would be remembered. The job has @credentials and @run.
  module CloudflareRecords
    CLOUDFLARE_API = "https://api.cloudflare.com/client/v4".freeze

    private

    # A requested instance's DNS name that Cloudflare has a record of already, made by hand or for something else: its apply
    # would create the instance and then fail on the record. Only the worker asks, and Cloudflare itself: the form never
    # looks a new name up in DNS, whose "no such name" a resolver may then remember after the record is made. Asked before
    # its pull request opens, when it is planned again and before it is merged.
    def refuse_recorded_name!(change, log, nothing: "nothing was pushed")
      return unless change.kind == "request" && (values = change.files.first.to_h["write"])

      dns_name = Generated::InstanceFile.full_dns_name(values) or return
      if recorded_names(values.fetch("dns_zone"), [ dns_name ], nothing:).any?
        raise Runs::Failure.new("refused", "#{dns_name} already has a DNS record in Cloudflare: remove it there, or choose another name, then request the instance again. #{nothing.upcase_first}")
      end

      log.console("No DNS record in Cloudflare for #{dns_name}.")
    end

    # The names, of these full ones in the zone, that have a record. nothing: what wasn't done, for a failure's words.
    def recorded_names(zone_name, names, nothing: "nothing was pushed")
      zone = Integrations::Cloudflare.zones&.find { _1.name == zone_name }
      raise Runs::Failure.new("refused", "#{zone_name} isn't a zone the Cloudflare token can edit: #{nothing}") unless zone

      http = Integrations::Http.new(beat: -> { @run.beat! })
      names.select do |name|
        response = http.get("#{CLOUDFLARE_API}/zones/#{zone.id}/dns_records?name=#{CGI.escape(name)}", headers: { "Authorization" => "Bearer #{@credentials.fetch('cloudflare')}" })
        raise Runs::Failure.new("error", "Cloudflare didn't answer the record lookup for #{name} (HTTP #{response.status}): #{nothing}") unless response.ok?

        Array(response.json["result"]).any?
      end
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", e.message)
    end
  end
end
