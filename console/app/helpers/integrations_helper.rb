module IntegrationsHelper
  STATUS = {
    passed: [ :ok, "Working" ], failed: [ :fail, "Failed" ], untested: [ :warn, "Not tested since it changed" ]
  }.freeze

  def integration_status(integration, state = integration.status)
    case state
    when :not_set_up then tag.span("Not set up", class: "chip")
    when :checking then tag.span("Checking", class: "chip")
    when :expiring then status(:warn, "Expires #{integration_day(integration.credential_expires_at)}")
    else status(*STATUS.fetch(state))
    end
  end

  def integration_check_time(time) = time ? time.utc.strftime("%-d %b %H:%M UTC") : "never"

  def integration_day(time) = time.utc.to_date == Time.current.utc.to_date ? "today" : time.utc.strftime("%-d %b %Y")

  # "password, 41 days" or a dash; only the age, never the value.
  def integration_credential_age(integration)
    return "—" unless integration.credential?

    days = ((Time.current - integration.credential_set_at) / 1.day).floor
    safe_join([ "#{integration.catalog.secret.label.downcase}, #{pluralize(days, 'day')}", (tag.span("rotate", class: "chip ml-1") if integration.rotate?) ].compact, " ")
  end

  def integration_summary(integration)
    settings = integration.settings
    case integration.provider
    when "vsphere" then settings["server"] && "#{settings['server']}, user #{settings['user']}"
    when "github" then settings["repository"]
    when "cloudflare" then Array(settings["zones"]).join(", ").presence
    when "state_bucket" then settings["bucket"] && Integrations::Checks::StateBucket.prefixes(settings).map { "gs://#{settings['bucket']}/#{_1}" }.join(", ")
    when "fleet_cmdb", "opnsense" then settings["url"]
    end || "—"
  end

  def integration_setting_value(integration, field)
    value = integration.settings[field.name]
    value = Integrations::Checks::StateBucket.prefixes(integration.settings) if field.kind == :prefixes # one saved before TENANT-CREATE too
    %i[zones prefixes].include?(field.kind) ? Array(value).join(", ") : value
  end
end
