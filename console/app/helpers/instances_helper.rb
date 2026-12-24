module InstancesHelper
  # Links into fleet-cmdb's dashboard (P1-AGENTS, FR-1.3), or nil while its address isn't set. A host is found by
  # searching fleet-cmdb's fleet list for its hostname, which is the instance's name (cloud-init sets it on new VMs; the
  # VMs from before the console were named so too), so a VM enrolled before the console existed is found the same way.
  # The search matches part of a name or hostname (review R81-2); the list's link reads "Open in fleet-cmdb" as the
  # approved mockup does (INSTANCES-TABLE), and the search still lands on the host when its name is unique.
  def fleet_cmdb_host_url(instance) = fleet_cmdb_url("/?#{{ q: instance.name }.to_query}")

  def fleet_cmdb_url(path)
    base = fleet_cmdb_dashboard.to_s.delete_suffix("/")
    uri = URI.parse(base)
    origin = uri.is_a?(URI::HTTPS) && uri.host.present? && uri.path.blank? && uri.query.nil? && uri.fragment.nil? && uri.userinfo.nil?
    origin ? "#{base}#{path}" : nil
  rescue URI::InvalidURIError
    nil
  end

  # The fleet-cmdb integration's public dashboard address (owner, 2026-12-17), read once per page.
  def fleet_cmdb_dashboard
    return @fleet_cmdb_dashboard if defined?(@fleet_cmdb_dashboard)

    @fleet_cmdb_dashboard = Integrations::FleetCmdb.dashboard_url
  end

  # A link into fleet-cmdb: a new tab, said in words to screen readers rather than only by the arrow (review R81-6).
  def fleet_cmdb_link(text, url)
    link_to(url, class: "text-primary", target: "_blank", rel: "noopener noreferrer") do
      safe_join([ text, " ", tag.span("↗", "aria-hidden": "true"), tag.span(" (opens in a new tab)", class: "sr-only") ])
    end
  end
  def instance_state(instance) = status(*instance_state_of(instance))

  # One row of Instances (INSTANCES-TABLE): the instance, its state, its signals at warning or failure, which show as
  # chips, and its disk signal, whose use the Size cell shows.
  # It needs attention for a chip or a state at warning or failure; red when any is a failure.
  InstanceRow = Data.define(:instance, :state, :chips, :disk) do
    def level
      levels = [ state.first, *chips.map(&:level) ]
      return :fail if levels.include?(:fail)

      :warn if levels.include?(:warn)
    end

    def attention? = level.present?

    # Everything wrong with it, as [level, words, its signal, or nil for its state], its state first: being suspended or in a
    # state nobody knows, each signal, and each more reason of a signal's. Of one that no plan has read, only what its
    # checks found. One that is off isn't in trouble for that, and one not created or not in git is its Configuration's to say.
    def troubles
      read = instance.observed_at.present?
      own = [ state.first, { "Unknown" => "State not known" }.fetch(state.last, state.last), nil ] if read && !stopped? && instance.in_state && instance.in_git && state.first.in?(%i[warn fail])
      signals = chips.select { read || _1.label != "Configuration" }
      [ own, *signals.map { [ _1.level, _1.words, _1 ] }, *signals.flat_map { |signal| signal.reasons.reject { _1.cause == signal.cause }.map { [ _1.level, _1.words, _1 ] } } ].compact
    end

    # The first at level, as [words, its signal], or nil.
    def trouble(level) = troubles.find { _1.first == level }&.drop(1)

    def stopped? = state.last == "Stopped"
  end

  # Every instance's row, its signals read for all of them at once.
  # sources: the signals' rows when the caller has read them already (the bell reads them once for its two groups).
  # One that is rebooting says so in place of its state (INSTANCE-REBOOT), and one in maintenance has a badge under it.
  def instance_rows(instances, planning: [], sources: instance_signal_sources(instances))
    rebooting = Reboot.on(instances.map(&:tenant).uniq).where(state: "running").map { [ _1.root, _1.parameters["instance"] ] }
    instances.map do |instance|
      signals = instance_signals(instance, planning: planning.include?(instance.tenant), sources:)
      InstanceRow.new(instance:, state: rebooting.include?([ instance.tenant, instance.name ]) ? [ :off, "Rebooting" ] : instance_state_of(instance), chips: signals.select { _1.level.in?(%i[warn fail]) },
                      disk: signals.find { _1.label == "Disk" })
    end
  end

  # Where a rail signal links: the tab where it is acted on.
  def instance_signal_path(instance, signal) = instance_path(instance, tab: signal.tab, anchor: signal.anchor)

  # A Needs attention chip: the rail's label and value, linking to where it is explained, its level said in words.
  def instance_chip(instance, signal)
    link_to instance_signal_path(instance, signal), class: "attention-chip attention-#{signal.level}" do
      safe_join([ tag.span(signal.level == :fail ? "Failure: " : "Warning: ", class: "sr-only"), "#{signal.label}: #{signal.value}" ])
    end
  end

  # The Size cell: vCPU and memory, then the disk beneath, muted ("60 GB disk, 84% used"); "—" when the size isn't known.
  # The use is the Disk signal's, which reads only the root filesystem, shown when the reading is current (a stale one
  # is level :none). A hidden comma keeps the two lines apart for screen readers.
  def instance_size(row)
    instance = row.instance
    return "—" unless instance.size

    disk = row.disk
    used = disk.value if disk.level.in?(%i[ok warn fail])
    lines = [ "#{instance.num_cpus} vCPU, #{instance.memory_gb} GB memory" ]
    lines += [ tag.span(", ", class: "sr-only"), tag.span([ "#{instance.disk_gb} GB disk", used ].compact.join(", "), class: "inst-sub") ] if instance.disk_gb
    safe_join(lines)
  end

  # The Status cell: a dot and the state's words.
  def instance_status_dot(row) = tag.span(row.state.last, class: "dot-status dot-#{row.state.first}")

  # Instances with these filters (the Tenant select's among them) and changes.
  def instances_list_path(filters, **changes) = instances_path(filters.merge(changes).compact)

  # A column's head that sorts: ascending first, then descending, saying which it is. Status is the order without a choice.
  def instances_sort_link(filters, key, label)
    chosen = (filters[:sort] || "status") == key
    descending = chosen && filters[:dir] == "desc"
    link_to instances_list_path(filters, sort: key, dir: ("desc" if chosen && !descending)), "aria-current": ("true" if chosen) do
      safe_join([ label, (tag.span(descending ? " ↓" : " ↑", "aria-hidden": "true") if chosen), (tag.span(descending ? ", sorted descending" : ", sorted ascending", class: "sr-only") if chosen) ].compact)
    end
  end

  # An instance's tile: it runs, it is off, or it isn't known to be either.
  def instance_tile(instance) = list_tile(:instances, { "on" => :grn, "off" => :gry, "suspended" => :gry }.fetch(instance.power_state, :blu))

  # Its size: [words, label], or nil when none is known.
  def instance_reserved(instance)
    return unless instance.size

    [ [ instance.num_cpus, "vCPU" ], [ "#{instance.memory_gb} GB", "Memory" ], [ instance.disk_gb ? "#{instance.disk_gb} GB" : "—", "Disk" ] ]
  end

  # What it runs, and under it how old its image is, or that its support has ended.
  def instance_system(instance, images)
    family = ImageFamilies[instance.family]
    built = images[instance.ovf_path]&.built_at
    weeks = ((Time.current - built) / 1.week).floor if built
    sub = if family && !family.supported? then tag.small("Support ended", class: "bad")
    elsif weeks then tag.small(weeks.zero? ? "This week's image" : "#{pluralize(weeks, 'week')} old")
    end
    safe_join([ family&.label || "Unknown", sub ].compact, " ")
  end

  # A row's status, a link when it is acted on elsewhere than at the top of the instance's page.
  def instance_list_status(row)
    target = row.status.target
    path = case target
    when ChangeRequest then change_request_path(target)
    when :changes then activity_path(tenant: row.instance.tenant, instance: "#{row.instance.tenant}/#{row.instance.name}")
    when Array then instance_signal_path(*target)
    end
    list_status(row.status.kind, row.status.label, detail: row.status.detail, path:)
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
  INSTANCE_TABS = { "overview" => "Overview", "services" => "Services", "disks" => "Disks", "settings" => "Settings" }.freeze
  ACTION_TABS = { "install_service" => "services", "change_backups" => "postgres", "check_backups" => "postgres", "restore" => "postgres",
                  "resize" => "settings", "retire" => "settings", "move" => "settings", "rename" => "settings", "rebuild" => "settings" }.freeze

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

  # One signal on the page's health rail: a one-line state, a level for its mark, and the tab where it is acted on
  # (instance_signal_path). The Disk signal also names the filesystem it read (subject). A Services signal at warning or failure is one of its
  # reasons (cause: :check, :backups or :agent) and keeps them all (reasons), so the bell can leave out the one its
  # Backups group lists already and still show the rest (service_summary). A detail that says when the services check ran
  # keeps that time (at), for the exact time on hover.
  # words: what is wrong, alone, as the bell says it (NeedsYouHelper::TROUBLES) and as a row's one status does
  # (RowStatus); more: what more to say of it there.
  InstanceSignal = Data.define(:label, :value, :detail, :level, :tab, :anchor, :subject, :cause, :reasons, :at, :words, :more) do
    def initialize(value:, anchor: nil, subject: nil, cause: nil, reasons: [], at: nil, words: value, more: nil, **rest) = super
  end

  # The Services signal's words and levels for a backup check and a fleet agent's liveness that need attention.
  BACKUP_REASONS = { "waiting" => [ "Backup waiting", :warn ], "problem" => [ "Backup problem", :fail ], "failed" => [ "Backup check failed", :fail ] }.freeze
  AGENT_REASONS = { "offline" => [ "Agent offline", :fail, "Fleet agent offline" ], "stale" => [ "Agent stale", :warn, "Fleet agent not reporting" ] }.freeze

  # The rows the signals read, for many instances at once: a query for each kind of row, however many instances
  # (INSTANCES-TABLE), keyed by [tenant, name].
  # volume_mounts: each instance's attached volumes' mounts, which its Disk signal watches beside / (VOLUME-DISKS).
  SignalSources = Data.define(:services, :backup_checks, :service_checks, :sizes, :volume_mounts) do
    def initialize(volume_mounts: {}, **rest) = super
  end

  # disks_only: read only what the Disk signal needs of the sizes (SizeSample.disks_by_instance), not every sample in the
  # window, as the bell does on every page (TOPBAR-BELL).
  def instance_signal_sources(instances, disks_only: false)
    tenants = instances.map(&:tenant).uniq
    names = instances.map(&:name).uniq
    SignalSources.new(services: InstanceService.where(tenant: tenants, name: names).index_by { [ _1.tenant, _1.name ] },
                      backup_checks: BackupCheck.latest_by_instance("status", tenants:, names:),
                      service_checks: ServiceCheck.latest_by_instance(tenants:, names:),
                      sizes: disks_only ? SizeSample.disks_by_instance(tenants:, names:) : SizeSample.series_by_instance(tenants:, names:),
                      volume_mounts: Volume.mounts_by_instance(tenants:, names:))
  end

  # checking: the services check on its way (ServiceCheck.run_in_progress), which the instance's page passes.
  def instance_signals(instance, planning: false, checking: nil, sources: instance_signal_sources([ instance ]))
    key = [ instance.tenant, instance.name ]
    row = sources.services[key]
    [ configuration_signal(instance, planning), services_signal(instance, row, sources.service_checks[key], sources.backup_checks[key], checking),
      disk_signal(sources.sizes.fetch(key, []), sources.volume_mounts.fetch(key, [])) ]
  end

  # The fleet agent's host in fleet-cmdb as the worker last read it (FLEET-AGENT-SERVICE): "online", "stale" or "offline"
  # for an active host, else its enrollment state ("pending", "active", "revoked", "retired"), or nil when the console
  # stores no host or hasn't read it. Read after each install and services check (Runs::FleetEnrollment); the Services
  # signal fails for an agent offline and warns for one stale.
  def instance_fleet_liveness(instance) = instance.fleet_liveness

  # The Overview's Fleet agent card: its host's state in words, marked as the Services signal and the Agent cell mark it:
  # online ok, stale a warning, offline a failure, anything else (pending, not read yet, none stored) neutral.
  AGENT_STATUS = { "online" => :ok, "stale" => :warn, "offline" => :fail }.freeze

  def fleet_agent_status(instance)
    kind = AGENT_STATUS[instance_fleet_liveness(instance)]
    words = fleet_liveness_words(instance)
    kind ? status(kind, words) : tag.span(words, class: "dot-status dot-off")
  end

  # Whether a VM's services row (InstanceService) lists the fleet agent: whether it has the agent, since
  # FLEET-AGENT-SERVICE.
  def fleet_agent_listed?(row) = row&.services.to_h.key?(ServiceCatalog::FLEET_AGENT)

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
    changed = { words: "Changed outside the console", more: value } if instance.in_state && instance.in_git && level == :warn
    InstanceSignal.new(label: "Configuration", value:, detail:, level:, tab: "overview", **changed.to_h)
  end

  # Services: one signal for what is installed on the VM, since the Backups and Fleet agent signals were removed and
  # consolidated into it (owner, 2026-12-17). Precedence, as built, the first that applies:
  #   1. the services file: not recorded (none), edited by hand (warn) or no services (none);
  #   2. the worst of these reasons, failure before warning, ties in this order:
  #      a. the services check: tasks would change (warn) or the check failed (fail);
  #      b. PostgreSQL's backups: the latest backup check waiting (warn), a problem or failed (fail), on the PostgreSQL
  #         tab's Backups card;
  #      c. the fleet agent, installed: offline (fail) or stale (warn) in fleet-cmdb, on its card;
  #      the detail adds how many more reasons wait behind it;
  #   3. a check on its way (checking): "N services, checking" (none), the last result being about to go;
  #   4. no check yet (none), else "N services, in sync" (ok).
  # While a check is on its way, the last one's drift or failure isn't a reason (2a): it is no longer current. The instance
  # page alone passes checking; Instances and the bell keep the last result until the check ends.
  def services_signal(instance, row, check, backup_check, checking = nil)
    return InstanceSignal.new(label: "Services", value: "Not recorded", detail: "The next plan records them", level: :none, tab: "services") if row.nil?
    return InstanceSignal.new(label: "Services", value: "Edited by hand", detail: "Not the console's file", level: :warn, tab: "services", words: "Services edited by hand") if row.state == "edited"
    return InstanceSignal.new(label: "Services", value: "None", detail: "No services on main", level: :none, tab: "services") unless row.any?

    summary = service_summary(service_reasons(instance, row, (check unless checking), backup_check))
    return summary if summary

    count = pluralize(row.services.size, "service")
    if checking
      started = checking.started_at || checking.created_at
      return InstanceSignal.new(label: "Services", value: "#{count}, checking", detail: "Started #{time_ago_in_words(started)} ago", level: :none, tab: "services", at: started)
    end
    return InstanceSignal.new(label: "Services", value: count, detail: "Not checked yet", level: :none, tab: "services") unless check

    InstanceSignal.new(label: "Services", value: "#{count}, in sync", detail: checked_ago(check), level: :ok, tab: "services", at: check.checked_at)
  end

  # The worst of a Services signal's reasons, failure before warning, else the first; it keeps them all (reasons), and its
  # detail says how many more there are. nil with none.
  def service_summary(reasons)
    worst = reasons.find { _1.level == :fail } || reasons.first
    return unless worst

    more = reasons.size - 1
    worst.with(detail: more.positive? ? "#{worst.detail}; #{more} more" : worst.detail, reasons:)
  end

  # The Services signal's reasons at warning or failure, in its tie order. Each is a whole signal, so a new reason is one
  # more method here.
  def service_reasons(instance, row, check, backup_check)
    [ service_check_reason(check), backup_reason(row, backup_check), agent_reason(instance, row) ].compact
  end

  def service_check_reason(check)
    return if check.nil? || check.state == "in_sync"

    drifted = check.state == "drifted"
    value, level, words = drifted ? [ "#{pluralize(check.changed_tasks, 'task')} would change", :warn, "Services out of step" ] : [ "Check failed", :fail, "Services couldn't be checked" ]
    InstanceSignal.new(label: "Services", value:, detail: checked_ago(check), level:, tab: "services", cause: :check, at: check.checked_at, words:, more: drifted ? value : checked_ago(check))
  end

  def backup_reason(row, check)
    value, level = BACKUP_REASONS[check&.state]
    return unless value && row.backup_policy?

    InstanceSignal.new(label: "Services", value:, detail: checked_ago(check), level:, tab: "postgres", anchor: "backups", cause: :backups, more: checked_ago(check))
  end

  def agent_reason(instance, row)
    value, level, words = AGENT_REASONS[instance_fleet_liveness(instance)]
    return unless value && fleet_agent_listed?(row)

    InstanceSignal.new(label: "Services", value:, detail: "As fleet-cmdb reports", level:, tab: "overview", anchor: "agent_heading", cause: :agent, words:)
  end

  def checked_ago(check) = "Checked #{time_ago_in_words(check.checked_at)} ago"

  # The system disk's root filesystem and the instance's volumes at /srv/<name>: only the disks that can be resized and
  # monitored count, and other filesystems (/boot/efi, a separate /var, tmpfs) are ignored (SizeSample.monitored; owner,
  # 2026-12-19). The worst of them speaks for the instance (disk_rank). Only one measured within
  # STALE_AFTER is current.
  # Worst first: by level (filling within SizeSample::ALERT_WITHIN, then 80% used or more, then the rest), then current
  # before stale (STALE_AFTER), then the first to fill, then the fullest. A full filesystem that isn't growing still
  # outranks one that is growing slowly.
  def disk_rank(series)
    used = series.latest.bytes * 100.0 / series.latest.capacity
    level = if series.full_at && series.full_at < Time.current + SizeSample::ALERT_WITHIN then 0
    elsif used.round >= 80 then 1
    else 2
    end
    stale = series.latest.taken_at < Time.current - SizeSample::STALE_AFTER ? 1 : 0
    [ level, stale, series.full_at || SizeSample::FAR, -used ]
  end

  def disk_signal(series, volume_mounts = [])
    watched = series.select { _1.kind == "filesystem" && _1.subject.in?(SizeSample.monitored(volume_mounts)) && _1.latest.capacity.to_i.positive? }
    disk = watched.min_by { disk_rank(_1) }
    return InstanceSignal.new(label: "Disk", value: "Not measured", detail: "Read daily over SSH", level: :none, tab: "disks") unless disk

    percent = (disk.latest.bytes * 100.0 / disk.latest.capacity).round
    if disk.latest.taken_at < Time.current - SizeSample::STALE_AFTER
      return InstanceSignal.new(label: "Disk", value: "#{percent}% used", detail: "Last read #{time_ago_in_words(disk.latest.taken_at)} ago", level: :none,
                                tab: "disks", subject: disk.subject)
    end

    level = if disk.full_at && disk.full_at < Time.current + SizeSample::ALERT_WITHIN then :fail
    elsif percent >= 80 then :warn
    else :ok
    end
    detail = level == :fail ? "Fills by #{disk.full_at.utc.to_date.to_fs(:long)}" : "#{number_to_human_size(disk.latest.bytes)} of #{number_to_human_size(disk.latest.capacity)}"
    words = { fail: "Almost out of disk", warn: "Disk filling up" }[level]
    InstanceSignal.new(label: "Disk", value: "#{percent}% used", detail:, level:, tab: "disks", subject: disk.subject, words:, more: "#{percent}% used")
  end
end
