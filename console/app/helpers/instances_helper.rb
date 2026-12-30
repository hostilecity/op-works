module InstancesHelper
  # Links into Fleet Security's dashboard (P1-AGENTS, FR-1.3), or nil while its address isn't set. A host is found by
  # searching Fleet Security's fleet list for its hostname, which is the instance's name (cloud-init sets it on new VMs; the
  # VMs from before the console were named so too), so a VM enrolled before the console existed is found the same way.
  # The search matches part of a name or hostname (review R81-2); the list's link reads "Open in Fleet Security" as the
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

  # The Fleet Security integration's public dashboard address (owner, 2026-12-17), read once per page.
  def fleet_cmdb_dashboard
    return @fleet_cmdb_dashboard if defined?(@fleet_cmdb_dashboard)

    @fleet_cmdb_dashboard = Integrations::FleetCmdb.dashboard_url
  end

  # A link into Fleet Security: a new tab, said in words to screen readers rather than only by the arrow (review R81-6).
  def fleet_cmdb_link(text, url)
    link_to(url, class: "text-primary", target: "_blank", rel: "noopener noreferrer") do
      safe_join([ text, " ", tag.span("↗", "aria-hidden": "true"), tag.span(" (opens in a new tab)", class: "sr-only") ])
    end
  end
  # One row of Instances (INSTANCES-TABLE): the instance, its state, its signals at warning or failure, which show as
  # chips, and its disk signal, whose use the Size cell shows.
  InstanceRow = Data.define(:instance, :state, :chips, :disk) do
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
  # One that is rebooting, stopping or starting says so in place of its state (INSTANCE-REBOOT, INSTANCE-POWER), and one in maintenance has a badge under it.
  # What a check found on one before it was stopped from the console needs nobody until it is started (INSTANCE-POWER): only its
  # own page still says it.
  def instance_rows(instances, planning: [], sources: instance_signal_sources(instances))
    stopped = instances.select(&:stopped_here?).map { [ _1.tenant, _1.name ] }
    sources = sources.with(service_checks: sources.service_checks.except(*stopped), backup_checks: sources.backup_checks.except(*stopped)) if stopped.any?
    turning = Reboot.on(instances.map(&:tenant).uniq).where(state: "running").to_h { [ [ _1.root, _1.parameters["instance"] ], { "reboot" => "Rebooting", "stop" => "Stopping", "start" => "Starting" }.fetch(Reboot.noun(_1)) ] }
    instances.map do |instance|
      signals = instance_signals(instance, planning: planning.include?(instance.tenant), sources:)
      InstanceRow.new(instance:, state: turning[[ instance.tenant, instance.name ]]&.then { [ :off, _1 ] } || instance_state_of(instance), chips: signals.select { _1.level.in?(%i[warn fail]) },
                      disk: signals.find { _1.label == "Disk" })
    end
  end

  # Where a rail signal links: the tab where it is acted on.
  def instance_signal_path(instance, signal) = instance_path(instance, tab: signal.tab, anchor: signal.anchor)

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

  # An instance's tile on its tenant's page and its own: it runs, it is off, or it isn't known to be either.
  def instance_tile(instance) = list_tile(:instances, instance_tile_color(instance))

  def instance_tile_color(instance) = { "on" => :grn, "off" => :gry, "suspended" => :gry }.fetch(instance.power_state, :blu)

  # Its size: [words, label], or nil when none is known.
  def instance_reserved(instance)
    return unless instance.size

    [ [ instance.num_cpus, "vCPU" ], [ "#{instance.memory_gb} GB", "Memory" ], [ instance.disk_gb ? "#{instance.disk_gb} GB" : "—", "Disk" ] ]
  end

  # Whether it runs an older image than new instances of its system use, as its Settings tab says (rebuild_up_to_date?).
  def older_image?(instance)
    @current_images ||= ImageFamilies.all.keys.index_with { VmRequest.image(_1) }
    @built_images ||= Image.where.not(ova_path: nil).select(:id, :ova_path, :family, :built_at).index_by(&:ova_path)
    image = @built_images[instance.ovf_path]
    instance.image_current?(@current_images[instance.image_family(image)], image:) == false
  end

  # What it runs, and under it how old its image is, or that its support ends soon or has ended. newer: whether its family's current
  # image is a newer one, where the page knows, as its Settings tab says.
  def instance_system(instance, images, newer: false)
    name, words, css = instance_system_words(instance, images, newer:)
    safe_join([ name, (tag.small(words, class: css) if words) ].compact, " ")
  end

  # [ its name, the words under it or nil, their class when they are a warning ].
  def instance_system_words(instance, images, newer: false)
    family = ImageFamilies[instance.family]
    built = images[instance.ovf_path]&.built_at
    weeks = ((Time.current - built) / 1.week).floor if built
    return [ family.label, "Support ended", "bad" ] if family && !family.supported?
    return [ family.label, "Support #{family.support_warning}", "ends" ] if family&.ending?

    words = if newer then "Update available"
    elsif weeks then weeks.zero? ? "This week's image" : "#{pluralize(weeks, 'week')} old"
    end
    [ family&.label || "Unknown", words, nil ]
  end

  # A row's status, a link when it is acted on elsewhere than at the top of the instance's page.
  def instance_list_status(row) = list_status(row.status.kind, row.status.label, detail: row.line, path: instance_status_path(row))

  def instance_status_path(row)
    case (target = row.status.target)
    when ChangeRequest then change_request_path(target)
    when :changes then activity_path(tenant: row.instance.tenant, instance: "#{row.instance.tenant}/#{row.instance.name}")
    when Array then instance_signal_path(*target)
    end
  end

  # The OS select's choices: each image family, and Unknown for an instance without one.
  def instance_os_options = ImageFamilies.all.values.map { [ _1.label, _1.key ] } + [ %w[Unknown unknown] ]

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
  # role; the Backups tab is PostgreSQL's now. No tab for its ports (ACCESS-PORTS): a VM's exposed ports are on the Overview's
  # Network card, its rules its tenant's.
  INSTANCE_TABS = { "overview" => "Overview", "services" => "Services", "disks" => "Disks", "settings" => "Settings" }.freeze
  ACTION_TABS = { "install_service" => "services", "change_backups" => "postgres", "who_uses_postgres" => "postgres", "check_backups" => "postgres", "restore" => "postgres",
                  "choose_system" => "settings", "resize" => "settings", "retire" => "settings", "move" => "settings", "move_rail" => "settings", "rename" => "settings", "rebuild" => "settings" }.freeze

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

  # The fleet agent's host in Fleet Security as the worker last read it (FLEET-AGENT-SERVICE): "online", "stale" or "offline"
  # for an active host, else its enrollment state ("pending", "active", "revoked", "retired"), or nil when the console
  # stores no host or hasn't read it. Read after each install and services check (Runs::FleetEnrollment); the Services
  # signal fails for an agent offline and warns for one stale.
  def instance_fleet_liveness(instance) = instance.fleet_liveness

  # How the Overview's Fleet agent row marks its host's state, as the Services signal does: online ok, stale a warning,
  # offline a failure, anything else (pending, not read yet, none stored) neutral.
  AGENT_STATUS = { "online" => :ok, "stale" => :warn, "offline" => :fail }.freeze

  # Whether a VM's services row (InstanceService) lists the fleet agent: whether it has the agent, since
  # FLEET-AGENT-SERVICE.
  def fleet_agent_listed?(row) = row&.services.to_h.key?(ServiceCatalog::FLEET_AGENT)

  private

  def configuration_signal(instance, planning)
    checked = if planning then "Planning now"
    elsif instance.observed_at then with_times("Checked %s", local_time(instance.observed_at))
    else "Not checked yet"
    end
    value, level, detail =
      if !instance.in_state then [ "Not created yet", :warn, "In git, created at the next apply" ]
      elsif !instance.in_git then [ "No longer in git", :warn, instance.protected ? "Protected: never destroyed" : "Its file was removed" ]
      elsif instance.drift.empty? then [ "In step", :ok, checked ]
      else [ pluralize(instance.drift.size, "difference"), :warn, checked ]
      end
    changed = { words: differences_state(instance.drift), more: value } if instance.in_state && instance.in_git && level == :warn
    InstanceSignal.new(label: "Configuration", value:, detail:, level:, tab: "overview", anchor: ("drift_heading" if level == :warn), **changed.to_h)
  end

  # Services: one signal for what is installed on the VM, since the Backups and Fleet agent signals were removed and
  # consolidated into it (owner, 2026-12-17). Precedence, as built, the first that applies:
  #   1. the services file: not recorded (none), edited by hand (warn) or no services (none);
  #   2. the worst of these reasons, failure before warning, ties in this order:
  #      a. the services check: tasks would change (warn) or the check failed (fail);
  #      b. PostgreSQL's backups: the latest backup check waiting (warn), a problem or failed (fail), on the PostgreSQL
  #         tab's Backups card;
  #      c. the fleet agent, installed: offline (fail) or stale (warn) in Fleet Security, on its card;
  #      the detail adds how many more reasons wait behind it;
  #   3. no check yet, or one on its way (checking) (none), else "N services, in sync" (ok).
  # While a check is on its way, the last one's drift or failure isn't a reason (2a): it is no longer current. The instance
  # page alone passes checking; Instances and the bell keep the last result until the check ends.
  def services_signal(instance, row, check, backup_check, checking = nil)
    check = nil if checking
    return InstanceSignal.new(label: "Services", value: "Not recorded", detail: "The next plan records them", level: :none, tab: "services") if row.nil?
    return InstanceSignal.new(label: "Services", value: "Edited by hand", detail: "Not the console's file", level: :warn, tab: "services", words: "Services edited by hand") if row.state == "edited"
    return InstanceSignal.new(label: "Services", value: "None", detail: "No services on main", level: :none, tab: "services") unless row.any?

    summary = service_summary(service_reasons(instance, row, check, backup_check))
    return summary if summary

    count = pluralize(row.services.size, "service")
    return InstanceSignal.new(label: "Services", value: count, detail: "Not checked yet", level: :none, tab: "services") unless check

    InstanceSignal.new(label: "Services", value: "#{count}, in sync", detail: checked_ago(check), level: :ok, tab: "services", at: check.checked_at)
  end

  # The worst of a Services signal's reasons, failure before warning, else the first; it keeps them all (reasons), and its
  # detail says how many more there are. nil with none.
  def service_summary(reasons)
    worst = reasons.find { _1.level == :fail } || reasons.first
    return unless worst

    more = reasons.size - 1
    worst.with(detail: more.positive? ? with_times("%s; %s more", worst.detail, more) : worst.detail, reasons:)
  end

  # The Services signal's reasons at warning or failure, in its tie order. Each is a whole signal, so a new reason is one
  # more method here.
  def service_reasons(instance, row, check, backup_check)
    [ service_check_reason(check), backup_reason(instance, row, backup_check), agent_reason(instance, row) ].compact
  end

  def service_check_reason(check)
    return if check.nil? || check.state == "in_sync"

    drifted = check.state == "drifted"
    value, level, words = drifted ? [ "#{pluralize(check.changed_tasks, 'task')} would change", :warn, "Services out of step" ] : [ "Check failed", :fail, "Services couldn't be checked" ]
    InstanceSignal.new(label: "Services", value:, detail: checked_ago(check), level:, tab: "services", cause: :check, at: check.checked_at, words:, more: drifted ? value : checked_ago(check))
  end

  def backup_reason(instance, row, check)
    value, level = BACKUP_REASONS[check&.state]
    return if value.nil? || !row.backup_policy? || check.checked_again_soon?(instance)

    InstanceSignal.new(label: "Services", value:, detail: checked_ago(check), level:, tab: "postgres", anchor: "backups", cause: :backups, more: checked_ago(check))
  end

  def agent_reason(instance, row)
    value, level, words = AGENT_REASONS[instance_fleet_liveness(instance)] unless instance.stopped_here? && instance.fleet_read_at&.after?(instance.stopped_at)
    return unless value && fleet_agent_listed?(row)

    InstanceSignal.new(label: "Services", value:, detail: "As Fleet Security reports", level:, tab: "overview", anchor: "agent_heading", cause: :agent, words:)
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
    detail = level == :fail ? "Fills by #{fills_on(disk.full_at)}" : "#{number_to_human_size(disk.latest.bytes)} of #{number_to_human_size(disk.latest.capacity)}"
    words = { fail: "Almost out of disk", warn: "Disk filling up" }[level]
    InstanceSignal.new(label: "Disk", value: "#{percent}% used", detail:, level:, tab: "disks", subject: disk.subject, words:, more: "#{percent}% used")
  end
end
