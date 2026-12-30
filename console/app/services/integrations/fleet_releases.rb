module Integrations
  # The fleet agent releases an install may choose (owner, 2026-12-17): the version is chosen when the agent is installed,
  # the latest by default, and recorded as the fleet_agent service's version input. After that, Fleet Security's rollouts
  # upgrade and roll back the enrolled agent; op-works pins no version.
  #
  # Fleet Security has no API that lists its releases: its agent API serves one release's files by version, and its operator
  # API reaches no release (its DEC-14). So the list is Fleet Security's release tags on GitHub (agent-v<version>, the tag the
  # role reads the release key from), the newest OFFERED, kept to those Fleet Security serves on the integration's address,
  # where the role downloads them. A version with a pre-release part (1.3.0-rc.1) is left out: the role installs X.Y.Z.
  #
  # Read in the web app (the install dialog, the Request instance Services step) and by the image build on the worker,
  # with no credential: Fleet Security's address and pin are the integration's settings, which aren't secret, and GitHub's
  # tags are public, read within GitHub's unauthenticated limit of 60 an hour per address. A reading that worked is kept
  # for KEPT; why one didn't is kept for FAILED_KEPT, so a page drawn again meanwhile doesn't ask GitHub again.
  class FleetReleases
    REPOSITORY = "hostilecity/fleet-security".freeze
    TAGS = "https://api.github.com/repos/#{REPOSITORY}/git/matching-refs/tags/agent-v".freeze
    TAG = %r{\Arefs/tags/agent-v(\d{1,4}\.\d{1,4}\.\d{1,4})\z}
    OFFERED = 5
    # Seconds per connect, handshake and read: a web request waits for it, so its checks run side by side.
    TIMEOUT = 4
    KEPT = 5.minutes
    FAILED_KEPT = 1.minute

    class Unreadable < StandardError; end

    # versions: newest first, the latest first of all; problem: why there are none, or nil.
    Offer = Data.define(:versions, :problem) do
      def latest = versions.first

      def include?(version) = versions.include?(version)
    end

    # The releases offered for a VM of the image family (a key, or nil when unknown): Fleet Security's, kept to those the
    # family supports (ImageFamilies, ADR 0020). Never raises: an Offer with no versions says why.
    def self.offer(family: nil, settings: nil)
      Offer.new(versions(family:, settings:), nil)
    rescue Unreadable => e
      Offer.new([], e.message)
    end

    # As offer, for an install's form (the dialog, the Request instance Services step): none, saying why, while Fleet Security
    # isn't set up, without reading anything.
    def self.for_install(family:)
      return Offer.new([], "Fleet Security isn't set up in Settings, Integrations") unless FleetCmdb.ready?

      offer(family:)
    end

    # As offer, newest first, or Unreadable saying why there are none.
    def self.versions(family: nil, settings: nil)
      settings ||= Integration.for("fleet_cmdb").settings
      url = settings.to_h["url"].presence or raise Unreadable, "Fleet Security's API address isn't saved in Settings, Integrations"

      found = cached([ "fleet_releases", url, settings["certificate_sha256"] ]) { read(url, settings["certificate_sha256"]) }
      gate = family && ImageFamilies[family]
      found = found.select { gate.fleet_agent?(_1) } if gate
      raise Unreadable, "Fleet Security serves no agent release that supports #{gate.label}" if found.empty?

      found
    end

    # A reading that worked, kept KEPT; or, for FAILED_KEPT, why it didn't, raised again without asking anyone.
    def self.cached(key)
      failed = Rails.cache.read([ *key, "failed" ])
      raise Unreadable, failed if failed

      Rails.cache.fetch(key, expires_in: KEPT) { yield }
    rescue Unreadable => e
      Rails.cache.write([ *key, "failed" ], e.message, expires_in: FAILED_KEPT) unless failed
      raise
    end

    def self.read(url, pin)
      tagged = tags.first(OFFERED)
      raise Unreadable, "#{REPOSITORY} on GitHub has no agent release tag" if tagged.empty?

      checked = tagged.map { |version| Thread.new { [ version, served(url, pin, version) ] } }.map(&:value)
      problem = checked.map(&:last).grep(String).first
      raise Unreadable, problem if problem

      found = checked.select { _2 == true }.map(&:first)
      raise Unreadable, "Fleet Security serves none of the newest agent releases (#{tagged.join(', ')}): import one on its Agents page" if found.empty?

      found
    end

    # GitHub's agent-v tags, as bare versions, newest first.
    def self.tags
      response = Http.new(timeout: TIMEOUT).get(TAGS, headers: { "Accept" => "application/vnd.github+json" })
      raise Unreadable, limited(response) || "GitHub answered HTTP #{response.status} for #{REPOSITORY}'s release tags" unless response.status == 200

      refs = response.json
      raise Unreadable, "GitHub's answer for #{REPOSITORY}'s release tags wasn't a list" unless refs.is_a?(Array)

      refs.filter_map { _1["ref"].to_s[TAG, 1] if _1.is_a?(Hash) }.uniq.sort_by { Gem::Version.new(_1) }.reverse
    rescue Http::Unreachable => e
      raise Unreadable, "Couldn't reach GitHub for #{REPOSITORY}'s release tags (#{e.message})"
    end

    # Why GitHub refused, when it was its rate limit (x-ratelimit-remaining 0), with when it resets; else nil.
    def self.limited(response)
      return nil unless response.header("x-ratelimit-remaining") == "0"

      reset = response.header("x-ratelimit-reset").to_s[/\A\d{1,12}\z/]
      "GitHub's unauthenticated limit (60/hour) is used up#{" until #{Time.at(reset.to_i).utc.strftime('%H:%M')} UTC" if reset}"
    end

    # true when Fleet Security serves the release's manifest, false when it doesn't have it, or why it couldn't tell.
    def self.served(url, pin, version)
      status = Http.new(pin:, timeout: TIMEOUT).get("#{url}/api/v1/releases/#{version}/manifest").status
      return true if status == 200
      return false if status == 404

      "Fleet Security answered HTTP #{status} for release #{version}"
    rescue Http::Unreachable => e
      "Couldn't reach Fleet Security (#{e.message})"
    end
    private_class_method :cached, :read, :tags, :limited, :served
  end
end
