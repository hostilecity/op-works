# Services (P4-INSTALL, ADR 0009): how a check reads, and an input's value as the page may show it. The marketplace
# (SERVICES-MARKETPLACE, NEW-LOOK): a service's glyph, its row's state, and an input's field.
module ServicesHelper
  # The catalog's closed list of glyphs (ServiceCatalog::ICONS), drawn inline: no vendor logos (FR-S.6).
  SERVICE_GLYPHS = {
    "container" => '<rect x="3" y="10" width="5" height="4"/><rect x="9" y="10" width="5" height="4"/><rect x="15" y="10" width="5" height="4"/><rect x="9" y="5" width="5" height="4"/><path d="M2 17c1.5 2.5 4.5 3.5 9 3.5 5.5 0 9-2.5 10.5-7"/>',
    "database" => '<ellipse cx="12" cy="5.5" rx="7.5" ry="2.8"/><path d="M4.5 5.5v13c0 1.6 3.4 2.8 7.5 2.8s7.5-1.2 7.5-2.8v-13"/><path d="M4.5 12c0 1.6 3.4 2.8 7.5 2.8s7.5-1.2 7.5-2.8"/>',
    "runner" => '<circle cx="12" cy="12" r="9"/><path d="M10 8.5v7l6-3.5z"/>',
    "agent" => '<path d="M3 12h4l3-7 4 14 3-7h4"/>',
    "network" => '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
    "monitor" => '<rect x="3" y="4" width="18" height="12" rx="1.5"/><path d="M7 12l3-3 2 2 4-4M9 20h6M12 16v4"/>',
    "storage" => '<rect x="3" y="4" width="18" height="6" rx="1.5"/><rect x="3" y="14" width="18" height="6" rx="1.5"/><path d="M7 7h.01M7 17h.01"/>',
    "mail" => '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 7l9 6 9-6"/>',
    "box" => '<path d="M21 8l-9-5-9 5v8l9 5 9-5V8z"/><path d="M3 8l9 5 9-5M12 13v8"/>',
    "shield" => '<path d="M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6z"/><path d="M8.5 12l2.5 2.5 4.5-5"/>',
    "tunnel" => '<path d="M7.5 18.5h9.75a3.75 3.75 0 0 0 .6-7.45A5.5 5.5 0 0 0 7.3 9.6 4.5 4.5 0 0 0 7.5 18.5z"/><path d="M10 14.5h5M13 12.5l2 2-2 2"/>'
  }.freeze

  # A service's glyph in its coloured tile, or bare (tile: false) for a tab.
  def service_icon(entry, size: 22, small: false, tile: true)
    svg = tag.svg(SERVICE_GLYPHS.fetch(entry.icon, SERVICE_GLYPHS["box"]).html_safe, width: size, height: size, viewBox: "0 0 24 24", fill: "none", stroke: "currentColor",
                  "stroke-width": "1.9", "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true")
    tile ? tag.span(svg, class: [ "svc-ico", "svc-ico-#{entry.icon}", ("sm" if small) ]) : svg
  end

  # Whether the instance's services file on main lists docker, so its Services tab offers Restart services and a failed
  # restart's page offers Retry (MOVE-RESTARTS-SERVICES). Never the console's own instance: restarting its Docker would
  # stop the worker running the restart, part way (docs/runbooks/move-console-to-tenant.md restarts it by hand).
  def restarts_services?(instance) = InstanceService.for(instance)&.services.to_h.key?("docker") && !MoveRequest.console_vm?(instance)

  # Whether a service is one the worker never touches on this instance, as it is the console's own (Runs::AnsibleWork#playbook):
  # its tab offers neither its settings nor Remove, which would be approved and do nothing.
  def kept_on_console?(instance, name) = Runs::AnsibleWork::KEPT_ON_CONSOLE.include?(name) && MoveRequest.console_vm?(instance)

  # The instance a services_restart run restarted, while it's current and still has docker, for its page's Retry.
  def services_restart_retry(run)
    return unless run.job_type == "services_restart" && run.failed?

    instance = InstanceNames.new.instance_of(run)
    instance if instance && restarts_services?(instance)
  end

  # What a field for an input says under it, by the input's type.
  def service_input_hint(spec)
    { "identifiers" => "Names separated by commas.", "labels" => "Labels separated by commas.", "secret" => "The name of a service secret (Settings, Service secrets), never the value.",
      "subnet24" => "A private /24, such as 172.30.5.0/24.", "repository" => "owner/name.", "time" => "As HH:MM. #{spec['description']}".strip,
      "count" => "A whole number. #{spec['description']}".strip }.fetch(spec["type"], spec["description"].to_s)
  end

  # An input's value as a field shows it: a list joined by commas, a secret by its name.
  def service_input_text(value)
    case value
    when Array then value.join(", ")
    when Hash then value["secret"]
    else value
    end
  end

  # The service's glyph as a row's tile (NEW-LOOK), whose colour is its state.
  def service_tile(entry, color) = tag.span(service_icon(entry, size: 21, tile: false), class: "ico #{color}")

  # What a service is, in one line: the first sentence of the catalog's description. The install dialog has all of it.
  def service_summary_line(entry) = entry.description.to_s[/\A.+?[.!?](?=\s|\z)/m] || entry.description

  # A service's row: [its tile's colour, its status's kind, the status, a detail]. What the Ansible check found is said once,
  # above the list, as it is of all of them; the fleet agent's detail is its host's in Fleet Security.
  SERVICE_ROWS = { installed: %i[grn ok], installing: %i[blu run], removing: %i[blu run], failed: %i[red bad], not_offered: %i[gry idle], available: %i[gry off] }.freeze
  SERVICE_WORDS = { installed: "Installed", installing: "Installing", removing: "Removing", failed: "Install failed", not_offered: "Not offered", available: "Available" }.freeze
  AGENT_ROWS = { "online" => %i[grn ok], "stale" => [ :amb, :warn, "Stale" ], "offline" => [ :red, :bad, "Offline" ] }.freeze

  def service_row(card, marketplace)
    color, kind = SERVICE_ROWS.fetch(card.state)
    words = SERVICE_WORDS.fetch(card.state)
    detail = case card.state
    when :installed
      if card.entry.agent?
        color, kind, away = AGENT_ROWS[marketplace.instance.fleet_liveness] || [ color, kind ]
        words = away || words
        away ? "In Fleet Security" : fleet_liveness_words(marketplace.instance)
      end
    when :installing then card.change ? "Change ##{card.change.id} #{service_change_words(card.change)}" : nil
    when :removing then "Change ##{card.change.id} #{service_change_words(card.change)}"
    when :not_offered then service_not_offered_words(card)
    end
    [ color, kind, words, detail ]
  end

  # { category => count } for the select: those the search leaves, and the chosen one even when it leaves none of it.
  def service_categories(marketplace, cards, chosen)
    counts = marketplace.categories(cards)
    chosen ? ServiceCatalog::CATEGORIES.keys.index_with { counts[_1] || (0 if _1 == chosen) }.compact : counts
  end

  # A run's tile where a service's tab lists its latest ones: it went well, is on its way, failed, or was stopped.
  RUN_TILES = { "succeeded" => %i[check grn], "queued" => %i[clock blu], "running" => %i[refresh blu], "failed" => %i[alert red] }.freeze

  def service_run_tile(run) = list_tile(*RUN_TILES.fetch(run.state, %i[minus gry]), size: 16)

  # A change's, by the kind of its status in Activity (ActivityHelper#change_row_status).
  CHANGE_TILES = { ok: :check, bad: :alert, wait: :up, run: :refresh, held: :clock, off: :minus }.freeze

  def service_change_tile(kind) = list_tile(CHANGE_TILES.fetch(kind), ActivityHelper::TILES.fetch(kind), size: 16)

  # A status a tab's helper gives as [words, the dot's class], as a row's: its status, and its tile's colour.
  DOTS = { "warn" => %i[warn amb], "bad" => %i[bad red], "off" => %i[off gry], "busy" => %i[run blu], "info" => %i[run blu] }.freeze

  def service_dot(words, dot, **) = list_status(DOTS.fetch(dot, %i[ok grn]).first, words, **)
  def service_dot_color(dot) = DOTS.fetch(dot, %i[ok grn]).last

  # The latest Ansible check of all the services, as the row above the list: [icon, tile colour, words]. While another is on
  # its way (running), that one, as the result it replaces is about to go.
  def service_check_row(check, running:)
    return [ :refresh, :blu, "Checking" ] if running
    return [ :clock, :gry, "Not checked yet" ] unless check

    case check.state
    when "in_sync" then [ :check, :grn, "As they should be" ]
    when "drifted" then [ :warning, :amb, "Not as they should be: #{pluralize(check.changed_tasks, 'difference')}" ]
    else [ :alert, :red, "Check failed" ]
    end
  end

  # Why a card isn't offered, in one line: the GitHub runner links to the GitHub integration (RUNNER-REGISTRATION-SCOPE).
  def service_not_offered_words(card)
    return access_integration_words if card.entry.terraform? && card.message.nil?
    card.message == ServiceMarketplace::RUNNER_NEEDS ? runner_integration_words : card.message || "The console can't install it"
  end

  # The same for Cloudflare Access: what its token or its account still needs.
  def access_integration_words
    check = Integrations::Cloudflare.access
    cloudflare = ->(words) { link_to(words, edit_integration_path("cloudflare"), class: "text-primary") }
    if check.nil? then safe_join([ "Test ", cloudflare.("Cloudflare"), " first" ])
    elsif check.missing.any? then safe_join([ cloudflare.("Cloudflare's token"), " needs #{check.missing.to_sentence}" ])
    elsif check.unlisted then safe_join([ "Test ", cloudflare.("Cloudflare"), " again: its access apps couldn't be listed" ])
    else safe_join([ "Add One-time PIN in Cloudflare, under #{Integrations::CloudflareAccess::LOGIN_METHODS}, then test ", cloudflare.("Cloudflare"), " again" ])
    end
  end

  def runner_integration_words = safe_join([ "Set up the ", link_to("GitHub integration", edit_integration_path(Integrations::GithubApp::KEY), class: "text-primary"), " first" ])

  def service_change_words(change)
    { "proposing" => "is being checked", "waiting_for_approval" => "waits for your approval", "applying" => "is under way" }.fetch(change.state, "is open")
  end

  # What stopped a service's install, and how to go on: Retry while the request's own install may run again, Check and
  # approve when main as it is can be checked and approved (SERVICES-CHECK-APPROVE), else a services change (Edit settings,
  # or Plan again on the change that failed).
  def service_failure_words(card, marketplace)
    settings = card.entry.settings.any?
    if card.run.failure_reason == "needs_approval" && card.run.job_type == "service_install"
      return "Nothing was installed: its services changed after its request was approved. #{service_check_fix(marketplace, settings)}."
    end

    if (why = card.run.why)
      again = if marketplace.retry_install? then "press Retry"
      elsif marketplace.check_and_approve? then "check and approve"
      elsif card.run.job_type == "service_apply" && !marketplace.check_change then "try again on its change"
      else "review its change"
      end
      return safe_join([ why.sentence, why_next(why, again:) ].compact, " ")
    end

    stopped = card.task ? "It stopped at \"#{card.task}\"" : "It didn't finish"
    fix = if marketplace.retry_install?
      settings ? "If a setting is wrong (an expired token, say), change it with Edit settings; otherwise Retry" : "Retry runs it again"
    elsif card.run.job_type == "service_apply" && !marketplace.check_and_approve? && !marketplace.check_change
      "Try again on its change#{', or change its settings with Edit settings' if settings}"
    else service_check_fix(marketplace, settings)
    end
    "#{stopped}: #{card.message&.delete_suffix('.') || 'see the run'}. #{fix}."
  end

  # Check and approve's words on a failed card: what it does, or where its open change stands.
  def service_check_fix(marketplace, settings)
    if (change = marketplace.check_change)
      "Change ##{change.id} puts it right and #{service_change_words(change)}"
    elsif marketplace.check_and_approve?
      "Check and approve tries again, once you approve it#{'; Edit settings changes its settings instead' if settings}"
    else
      settings ? "Edit settings opens a services change that installs it again" : "A services change installs it again"
    end
  end

  # Where the VM's host stands in Fleet Security, as the worker last read it (FLEET-AGENT-SERVICE): its liveness for an active
  # host, else its enrollment state.
  FLEET_LIVENESS = { "online" => "Online in Fleet Security", "stale" => "Stale in Fleet Security", "offline" => "Offline in Fleet Security", "pending" => "Pending in Fleet Security",
                     "active" => "Enrolled, no heartbeat yet", "revoked" => "Revoked in Fleet Security", "retired" => "Retired in Fleet Security" }.freeze

  def fleet_liveness_words(instance)
    return "Not pre-registered by the console" unless instance.fleet_host_id
    return "Not read from Fleet Security yet" unless instance.fleet_read_at

    FLEET_LIVENESS.fetch(instance.fleet_liveness, "Unknown in Fleet Security")
  end

  # The services check on its way for the instance (ServiceCheck.run_in_progress), read once a page.
  def service_check_run(instance)
    @service_check_runs ||= {}
    key = [ instance.tenant, instance.name ]
    @service_check_runs.fetch(key) { @service_check_runs[key] = ServiceCheck.run_in_progress(instance) }
  end

  # The latest check's result; Checking, neutral, while another is on its way (running), as that result is about to go.
  def service_check_status(check, running: nil)
    return tag.span("Checking", class: "chip") if running
    return tag.span("Not checked yet", class: "hint") unless check

    case check.state
    when "in_sync" then status(:ok, "As they should be")
    when "drifted" then status(:warn, "Not as they should be: #{pluralize(check.changed_tasks, 'difference')}")
    else status(:fail, "Check failed")
    end
  end

  # A secret input shows the name it is read from, never a value (AC-4.3).
  def service_input_value(value)
    case value
    when Hash then tag.span("secret #{value['secret']}", class: "font-mono text-xs")
    when Array then tag.span(value.join(", "), class: "font-mono text-xs")
    else tag.span(value.to_s, class: "font-mono text-xs")
    end
  end
end
