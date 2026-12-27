module IntegrationsHelper
  ICONS = { "vsphere" => :instances, "vsphere_network" => :network, "github_app" => :branch, "cloudflare" => :cloud, "state_bucket" => :lines, "fleet_cmdb" => :activity, "opnsense" => :shield,
            "vm_access" => :key, "backup_bucket" => :database }.freeze
  # A row's tile, by its status.
  TILES = { ok: :grn, bad: :red, warn: :amb, run: :blu, off: :gry }.freeze

  # Its status in the list (NEW-LOOK; mockup settings-v3.html): [the mark's kind, its words, what goes under them or nil]. A
  # credential that is due for replacement says so, whatever its status.
  def integration_row_status(integration)
    kind, words, why = case integration.status
    when :passed then [ :ok, integration.provider == "vm_access" ? "Key is ready" : "Connected", integration_not_available(integration) ]
    when :failed then [ :bad, "Not working", integration.check_results.find { !_1["ok"] && !_1["optional"] }&.fetch("text") ]
    when :untested
      if integration.last_checked_at.nil? then [ :warn, "Not tested yet" ]
      else [ :warn, "Not tested", integration.test_unfinished? ? "Its last test didn't finish" : "It changed since its last test" ]
      end
    when :expiring then [ :warn, "Expires #{integration_day(integration.credential_expires_at)}" ]
    when :checking then [ :run, "Testing" ]
    else [ :off, "Not set up", integration_missing(integration) ]
    end
    [ kind, words, [ why, ("Time to replace its key" if integration.rotate?) ].compact.join(". ").presence ]
  end

  # What a Cloudflare token that passes its test can't be used for, as its last test found: "Tunnels not available", or nil.
  # Access only when it has one of its two permissions: with neither, nobody asked it to.
  def integration_not_available(integration)
    return unless integration.provider == "cloudflare"

    access = Integrations::Cloudflare.access(integration)
    missing = [ ("Tunnels" if Integrations::Cloudflare.tunnel_refusal(integration)), ("Access" if access && access.missing.one? && !access.unlisted) ].compact
    "#{missing.to_sentence} not available" if missing.any?
  end

  # "9 integrations, 1 not working".
  def integrations_total(integrations)
    failed = integrations.count { _1.status == :failed }
    [ "#{integrations.count(&:set_up?)} of #{integrations.size} set up", ("#{failed} not working" if failed.positive?) ].compact.join(", ")
  end

  # Why a saved integration isn't set up, when a required field was added since it was saved (fleet-cmdb's public
  # dashboard address, owner 2026-12-17), or nil.
  def integration_missing(integration)
    missing = integration.missing_fields
    return nil unless integration.credential? && missing.any?

    "Add the #{missing.map { _1.label.downcase }.to_sentence}, which it was saved without. The saved credential is kept."
  end

  def integration_check_time(time) = time ? time.utc.strftime("%-d %b %H:%M UTC") : "never"

  def integration_day(time) = time.utc.to_date == Time.current.utc.to_date ? "today" : time.utc.strftime("%-d %b %Y")

  # When a test of it last passed. The test of instance access opens its key and signs in nowhere, so that says nothing.
  def integration_last_worked(integration)
    return tag.span("—", class: "none") if integration.provider == "vm_access"

    integration.last_success_at ? integration_day_time(integration.last_success_at) : tag.span("Never", class: "none")
  end

  # The words for that: the time today, else the day; whole on hover. Days are UTC, as every time is.
  def integration_day_time(time)
    at, today = time.utc, Time.current.utc.to_date
    words = case today - at.to_date
    when 0 then at.strftime("Today, %H:%M UTC")
    when 1 then "Yesterday"
    else at.strftime(at.year == today.year ? "%-d %B" : "%-d %B %Y")
    end
    tag.time(words, datetime: at.iso8601, title: clock(at))
  end

  # How old its credential is, in words; nil before one is saved. Never the value.
  def integration_key_age(integration)
    time_ago_in_words(integration.credential_set_at).delete_prefix("about ").delete_prefix("almost ").delete_prefix("over ").upcase_first if integration.credential?
  end

  # What it connects to, without what its page has (the user, the prefixes); nil before it is saved.
  def integration_target(integration)
    settings = integration.settings
    case integration.provider
    when "vsphere", "vsphere_network" then settings["server"]
    when "github_app" then settings["repository"]
    when "cloudflare" then Array(settings["zones"]).join(", ").presence
    when "state_bucket", "backup_bucket" then settings["bucket"]
    when "fleet_cmdb", "opnsense" then settings["url"]&.delete_prefix("https://")
    when "vm_access" then "SSH" if settings["user"]
    end
  end

  def integration_setting_value(integration, field)
    value = integration.settings[field.name]
    value = Integrations::Checks::StateBucket.prefixes(integration.settings) if field.kind == :prefixes # one saved before TENANT-CREATE too
    %i[zones prefixes].include?(field.kind) ? Array(value).join(", ") : value
  end
end
