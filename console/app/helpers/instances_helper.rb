module InstancesHelper
  # Links into fleet-cmdb's dashboard (P1-AGENTS, FR-1.3), or nil while its address isn't set. A host is found by
  # searching fleet-cmdb's fleet list for its hostname, which is the instance's name (cloud-init sets it on new VMs; the
  # VMs from before the console were named so too), so a VM enrolled before the console existed is found the same way.
  # The search matches part of a name or hostname (review R81-2); the list's link reads "Open in fleet-cmdb" as the
  # approved mockup does (INSTANCES-TABLE), and the search still lands on the host when its name is unique.
  def fleet_cmdb_host_url(instance) = fleet_cmdb_url("/?#{{ q: instance.name }.to_query}")

  def fleet_cmdb_url(path)
    base = Rails.configuration.x.console[:fleet_cmdb_dashboard_url].to_s.delete_suffix("/")
    uri = URI.parse(base)
    origin = uri.is_a?(URI::HTTPS) && uri.host.present? && uri.path.blank? && uri.query.nil? && uri.fragment.nil? && uri.userinfo.nil?
    origin ? "#{base}#{path}" : nil
  rescue URI::InvalidURIError
    nil
  end

  # The Agent cell on Instances (INSTANCES-TABLE): the row's Fleet agent signal (FLEET-AGENT-SERVICE), whether its
  # services file lists the agent and how fleet-cmdb last had the host, with a link to find it there.
  def instance_agent(instance, signal)
    css = { ok: "dot-ok", warn: "dot-warn" }.fetch(signal.level, "dot-off")
    url = fleet_cmdb_host_url(instance) if signal.subject
    safe_join([ tag.span(signal.value, class: "dot-status #{css}"), (tag.span(fleet_cmdb_link("Open in fleet-cmdb", url), class: "inst-sub whitespace-nowrap") if url) ].compact, " ")
  end

  # A link into fleet-cmdb: a new tab, said in words to screen readers rather than only by the arrow (review R81-6).
  def fleet_cmdb_link(text, url)
    link_to(url, class: "text-primary", target: "_blank", rel: "noopener noreferrer") do
      safe_join([ text, " ", tag.span("↗", "aria-hidden": "true"), tag.span(" (opens in a new tab)", class: "sr-only") ])
    end
  end
  def instance_state(instance) = status(*instance_state_of(instance))

  # One row of Instances (INSTANCES-TABLE): the instance, its state, its signals at warning or failure, which show as
  # chips, and its disk signal, whose use the Size cell shows. It needs attention for a chip or a state at warning or
  # failure; red when any is a failure.
  InstanceRow = Data.define(:instance, :state, :chips, :disk, :agent) do
    def level
      levels = [ state.first, *chips.map(&:level) ]
      return :fail if levels.include?(:fail)

      :warn if levels.include?(:warn)
    end

    def attention? = level.present?

    def stopped? = state.last == "Stopped"
  end

  # Every instance's row, its signals read for all of them at once.
  # sources: the signals' rows when the caller has read them already (the bell reads them once for its two groups).
  def instance_rows(instances, planning: [], sources: instance_signal_sources(instances))
    instances.map do |instance|
      signals = instance_signals(instance, planning: planning.include?(instance.tenant), sources:)
      InstanceRow.new(instance:, state: instance_state_of(instance), chips: signals.select { _1.level.in?(%i[warn fail]) },
                      disk: signals.find { _1.label == "Disk" }, agent: signals.find { _1.label == "Fleet agent" })
    end
  end

  # A Needs attention chip: the rail's label and value, linking to the tab that explains it, its level said in words.
  def instance_chip(instance, signal)
    link_to instance_path(instance, tab: signal.tab, anchor: signal.anchor), class: "attention-chip attention-#{signal.level}" do
      safe_join([ tag.span(signal.level == :fail ? "Failure: " : "Warning: ", class: "sr-only"), "#{signal.label}: #{signal.value}" ])
    end
  end

  # The Size cell: vCPU and memory, then the disk beneath, muted ("60 GB disk, 84% used"); "—" when the size isn't known.
  # The use is the Disk signal's, shown only when it read the root filesystem (another filesystem's use isn't the VM
  # disk's; its chip names it) and the reading is current (a stale one is level :none). A hidden comma keeps the two
  # lines apart for screen readers.
  def instance_size(row)
    instance = row.instance
    return "—" unless instance.size

    disk = row.disk
    used = disk.value if disk.subject == "/" && disk.level.in?(%i[ok warn fail])
    lines = [ "#{instance.num_cpus} vCPU, #{instance.memory_gb} GB memory" ]
    lines += [ tag.span(", ", class: "sr-only"), tag.span([ "#{instance.disk_gb} GB disk", used ].compact.join(", "), class: "inst-sub") ] if instance.disk_gb
    safe_join(lines)
  end

  # The Status cell: a dot and the state's words.
  def instance_status_dot(row) = tag.span(row.state.last, class: "dot-status dot-#{row.state.first}")

  # Instances with these filters (the Tenant select's among them) and changes.
  def instances_list_path(filters, **changes) = instances_path(filters.merge(changes).compact)

  # A header that sorts: ascending first, then descending; aria-sort only on the header chosen.
  def instances_sort_header(filters, key, label, css: nil)
    chosen = filters[:sort] == key
    descending = chosen && filters[:dir] == "desc"
    tag.th(scope: "col", role: "columnheader", class: css, "aria-sort": (descending ? "descending" : "ascending" if chosen)) do
      link_to instances_list_path(filters, sort: key, dir: ("desc" if chosen && !descending)) do
        safe_join([ label, (tag.span(descending ? " ↓" : " ↑", "aria-hidden": "true") if chosen) ].compact)
      end
    end
  end

  # The OS select's choices: each image family, and Unknown for an instance without one.
  def instance_os_options = ImageFamilies.all.values.map { [ _1.label, _1.key ] } + [ %w[Unknown unknown] ]

  # The OS and image cell: the family (or Unknown) and the week of the console image it was created from, with a
  # Support ended chip past the family's support end (UBI-MOCKUPS).
  def instance_os(instance, images)
    family = ImageFamilies[instance.family]
    week = images[instance.ovf_path]&.version.to_s[/-(w\d+(?:-\d+)?)\z/, 1]
    safe_join([ family&.label || "Unknown", (tag.span("Support ended", class: "attention-chip attention-fail ml-1.5") if family && !family.supported?),
                (tag.span("Image #{week}", class: "inst-sub") if week) ].compact, " ")
  end

  # The Address cell: DNS name, the IP beneath, or why there is none.
  def instance_address(instance)
    ip = if instance.ipv4 then tag.span(instance.ipv4, class: "inst-sub font-mono")
    elsif instance.power_state == "off" then tag.span("No IP while stopped", class: "inst-sub")
    end
    safe_join([ (tag.span(instance.dns_name, class: "font-mono text-xs") if instance.dns_name), ip ].compact, " ").presence || "—"
  end

  # [status kind, words] for an instance's state, as Instances shows it and Overview counts it.
  def instance_state_of(instance)
    return [ :warn, "Not created yet" ] unless instance.in_state
    return [ :warn, "Not in git" ] unless instance.in_git

    case instance.power_state
    when "on" then [ :ok, "Running" ]
    when "off" then [ :fail, "Stopped" ]
    when "suspended" then [ :warn, "Suspended" ]
    else [ :warn, "Unknown" ]
    end
  end

  # The instance page's tabs (INSTANCE-REDESIGN; mockups instance-v2-*.html). A refused form renders the page again on
  # the tab it came from, and a redirect names its tab.
  # Between Services and Settings, a tab per service that is on main and applied (SERVICES-MARKETPLACE), keyed by its
  # role; the Backups tab is PostgreSQL's now. No Access tab (ACCESS-PORTS): a VM's exposed ports are on the Overview's
  # Network card, its rules its tenant's.
  INSTANCE_TABS = { "overview" => "Overview", "services" => "Services", "settings" => "Settings" }.freeze
  ACTION_TABS = { "install_service" => "services", "change_backups" => "postgres", "check_backups" => "postgres", "restore" => "postgres",
                  "resize" => "settings", "retire" => "settings", "move" => "settings" }.freeze

  # The page's marketplace, read once per request.
  def instance_marketplace(instance = @instance) = (@instance_marketplace ||= ServiceMarketplace.new(instance, request: @services_request || ServicesRequest.new(instance:)))

  # The service tabs this VM has: [catalog entries].
  def instance_service_tabs = instance_marketplace.tab_entries

  # The tab shown: the one asked for, else the action's; a service tab the VM hasn't got shows Services.
  def instance_tab
    wanted = params[:tab].presence || ACTION_TABS.fetch(action_name, "overview")
    return wanted if INSTANCE_TABS.key?(wanted) || instance_service_tabs.any? { _1.name == wanted }

    ServiceCatalog::NAME.match?(wanted.to_s) && StoredCatalog.latest&.entries&.key?(wanted) ? "services" : "overview"
  end

  # Every tab a Refresh may return to: the fixed ones, and any role's.
  def instance_tabs = INSTANCE_TABS.keys + StoredCatalog.latest&.entries.to_h.keys

  # Where the VM's network card is, as main has it: a tenant's network (ACCESS-SEGMENTS), a legacy /24 its generated
  # file names or the last plan read from main's file, or unknown before a plan has read it.
  def instance_network(instance, values)
    return "Tenant #{Tenant.by_key(instance.tenant)&.network_tenant&.name || Tenants::Roots.name_of(instance.tenant)}" if Tenant.placed?(instance)
    return "Legacy #{values.fetch('network', 'public')} /24" if values
    return "Legacy #{instance.network} /24" if instance.network

    safe_join([ "Not recorded", tag.span(": created before the console", class: "hint") ])
  end

  # One signal on the page's health rail: a one-line state, a level for its mark, and the tab where it is acted on. The
  # Disk signal also names the filesystem it read (subject).
  InstanceSignal = Data.define(:label, :value, :detail, :level, :tab, :anchor, :subject) do
    def initialize(anchor: nil, subject: nil, **rest) = super
  end

  # The rows the signals read, for many instances at once: a query for each kind of row, however many instances
  # (INSTANCES-TABLE), keyed by [tenant, name].
  SignalSources = Data.define(:services, :backup_checks, :service_checks, :sizes)

  # disks_only: read only what the Disk signal needs of the sizes (SizeSample.disks_by_instance), not every sample in the
  # window, as the bell does on every page (TOPBAR-BELL).
  def instance_signal_sources(instances, disks_only: false)
    tenants = instances.map(&:tenant).uniq
    names = instances.map(&:name).uniq
    SignalSources.new(services: InstanceService.where(tenant: tenants, name: names).index_by { [ _1.tenant, _1.name ] },
                      backup_checks: BackupCheck.latest_by_instance("status", tenants:, names:),
                      service_checks: ServiceCheck.latest_by_instance(tenants:, names:),
                      sizes: disks_only ? SizeSample.disks_by_instance(tenants:, names:) : SizeSample.series_by_instance(tenants:, names:))
  end

  def instance_signals(instance, planning: false, sources: instance_signal_sources([ instance ]))
    key = [ instance.tenant, instance.name ]
    row = sources.services[key]
    [ configuration_signal(instance, planning), backups_signal(row, sources.backup_checks[key]), services_signal(row, sources.service_checks[key]),
      agent_signal(instance, row), disk_signal(sources.sizes.fetch(key, [])) ]
  end

  private

  def configuration_signal(instance, planning)
    checked = if planning then "Planning now"
    elsif instance.observed_at then "Checked #{clock(instance.observed_at)}"
    else "Not checked yet"
    end
    value, level, detail =
      if !instance.in_state then [ "Not created yet", :warn, "In git, created at the next apply" ]
      elsif !instance.in_git then [ "No longer in git", :warn, instance.protected ? "Protected: never destroyed" : "Applying main would destroy it" ]
      elsif instance.drift.empty? then [ "In step", :ok, checked ]
      else [ pluralize(instance.drift.size, "difference"), :warn, checked ]
      end
    InstanceSignal.new(label: "Configuration", value:, detail:, level:, tab: "overview")
  end

  def backups_signal(row, check)
    # Backups are part of PostgreSQL (SERVICES-MARKETPLACE): the signal lands on its tab's Backups card.
    unless row&.backup_policy?
      return InstanceSignal.new(label: "Backups", value: "No policy", detail: "Not backed up", level: :none, tab: "postgres", anchor: "backups")
    end
    return InstanceSignal.new(label: "Backups", value: "Not checked yet", detail: "Checked daily", level: :none, tab: "postgres", anchor: "backups") unless check

    value = { "ok" => "Up to date", "waiting" => "Waiting", "problem" => "Problem", "failed" => "Check failed" }.fetch(check.state)
    InstanceSignal.new(label: "Backups", value:, detail: "Checked #{time_ago_in_words(check.checked_at)} ago", level: BackupsHelper::KINDS.fetch(check.state), tab: "postgres",
                       anchor: "backups")
  end

  def services_signal(row, check)
    return InstanceSignal.new(label: "Services", value: "Not recorded", detail: "The next plan records them", level: :none, tab: "services") if row.nil?
    return InstanceSignal.new(label: "Services", value: "Edited by hand", detail: "Not the console's file", level: :warn, tab: "services") if row.state == "edited"
    return InstanceSignal.new(label: "Services", value: "None", detail: "No services on main", level: :none, tab: "services") unless row.any?

    count = pluralize(row.services.size, "service")
    return InstanceSignal.new(label: "Services", value: count, detail: "Not checked yet", level: :none, tab: "services") unless check

    value, level = case check.state
    when "in_sync" then [ "#{count}, in sync", :ok ]
    when "drifted" then [ "#{pluralize(check.changed_tasks, 'task')} would change", :warn ]
    else [ "Check failed", :fail ]
    end
    InstanceSignal.new(label: "Services", value:, detail: "Checked #{time_ago_in_words(check.checked_at)} ago", level:, tab: "services")
  end

  # Whether the VM's services file lists the fleet agent (FLEET-AGENT-SERVICE), and how fleet-cmdb last had its host:
  # online is fine, stale or offline is a warning. subject: "installed" when it is, for the Agent cell's link.
  def agent_signal(instance, row)
    unless row&.services.to_h.key?(ServiceCatalog::FLEET_AGENT)
      return InstanceSignal.new(label: "Fleet agent", value: "Not installed", detail: "Add it from Services", level: :none, tab: "services")
    end

    level = { "online" => :ok, "stale" => :warn, "offline" => :warn }.fetch(instance.fleet_liveness, :none)
    value = { "online" => "Online", "stale" => "Stale", "offline" => "Offline" }.fetch(instance.fleet_liveness, "Installed")
    InstanceSignal.new(label: "Fleet agent", value:, detail: fleet_liveness_words(instance), level:, tab: "services", subject: "installed")
  end

  # The filesystem that fills soonest, else the root, else the fullest; only one measured within STALE_AFTER is current.
  def disk_signal(series)
    disks = series.select { _1.kind == "filesystem" && _1.latest.capacity.to_i.positive? }
    filling = disks.select { _1.full_at && _1.full_at < Time.current + SizeSample::ALERT_WITHIN }
    disk = filling.min_by(&:full_at) || disks.find { _1.subject == "/" } || disks.max_by { _1.latest.bytes.to_f / _1.latest.capacity }
    return InstanceSignal.new(label: "Disk", value: "Not measured", detail: "Read daily over SSH", level: :none, tab: "services") unless disk

    percent = (disk.latest.bytes * 100.0 / disk.latest.capacity).round
    name = disk.subject == "/" ? "" : " of #{disk.subject}"
    if disk.latest.taken_at < Time.current - SizeSample::STALE_AFTER
      return InstanceSignal.new(label: "Disk", value: "#{percent}% used#{name}", detail: "Last read #{time_ago_in_words(disk.latest.taken_at)} ago", level: :none,
                                tab: "services", anchor: "sizes_heading", subject: disk.subject)
    end

    level = if filling.include?(disk) then :fail
    elsif percent >= 80 then :warn
    else :ok
    end
    detail = level == :fail ? "Fills by #{disk.full_at.utc.to_date.to_fs(:long)}" : "#{number_to_human_size(disk.latest.bytes)} of #{number_to_human_size(disk.latest.capacity)}"
    InstanceSignal.new(label: "Disk", value: "#{percent}% used#{name}", detail:, level:, tab: "services", anchor: "sizes_heading", subject: disk.subject)
  end
end
