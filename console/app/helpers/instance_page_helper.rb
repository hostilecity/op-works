# The instance page's header, banner, facts, tabs and Overview (NEW-LOOK; mockup instance-page-v3.html). What needs the
# owner is what the bell counts (NeedsYouHelper) and what the instance's row on Instances says (RowStatus), so the three
# never differ. Nothing is read from vSphere, the instance or GitHub to show the page.
module InstancePageHelper
  # What the bell has that a row's status leaves out: its list says "Off" and the bell's own group has these backups.
  ONLY_IN_BELL = %i[stopped backup_none restore_failed].freeze
  STATE_KINDS = %i[stopped suspended unknown not_created not_in_git unread].freeze

  # The instance as Instances lists it, its signals read once for the whole page.
  def instance_sources = (@instance_sources ||= instance_signal_sources([ @instance ]))

  def instance_row
    @instance_row ||= InstancesList.new(instance_rows([ @instance ], planning: (@planning ? [ @instance.tenant ] : []), sources: instance_sources)).rows.first
  end

  # What the bell lists for this instance.
  def instance_troubles = (@instance_troubles ||= needs_you_troubles.select { _1.instance == @instance })

  # The banner: the most urgent thing here that needs the owner, as shared/_banner's locals, or nil.
  def instance_banner
    status = instance_row.status
    own = { kind: status.kind, title: status.label, detail: safe_join([ status.detail, ("#{status.others} more #{'thing'.pluralize(status.others)} to look at" if status.others.positive?) ].compact, ". ").presence, path: instance_status_path(instance_row), go: status.kind == :wait ? "Review" : "Look into it" } if status.needs_you?
    others = instance_troubles.select { _1.kind.in?(ONLY_IN_BELL) }.map do |found|
      { kind: found.level == :fail && found.kind != :stopped ? :bad : :warn, title: format(NeedsYouHelper::TROUBLES.fetch(found.kind).one, @instance.name), detail: found.detail,
        path: (found.href unless found.kind == :stopped), go: "Look into it" }
    end
    [ own, *others ].compact.min_by.with_index { |banner, i| [ %i[bad wait warn].index(banner[:kind]), i ] }
  end

  # Under the name: "Running in shop", its badges after it.
  def instance_place
    words = @instance.observed_at || instance_reboot || instance_power ? instance_header_state(@instance) : "Not read yet"
    joined = words.in?([ "Running", "Stopped", "Suspended", "Rebooting", "Starting", "Stopping" ]) ? " in " : ", in "
    chips = [ maintenance_badge(instance_maintenance), (tag.span(safe_join([ icon(:lock, size: 13), "Protected" ]), class: "lockd", title: "Can't be retired or shrunk") if @instance.protected) ].compact
    safe_join([ tag.span(words, id: "instance_state"), joined, tenant_label(@instance.tenant, link: true), *chips.flat_map { [ " ", _1 ] } ])
  end

  # [ words, path, whether it is this one, how many things in it need the owner ] for each tab, a tab per service that is
  # on main and applied after Services (SERVICES-MARKETPLACE).
  def instance_tab_links(current)
    needing = instance_troubles.reject { _1.kind.in?(STATE_KINDS) }.map { Rack::Utils.parse_query(URI(_1.href).query)["tab"] }.tally
    InstancesHelper::INSTANCE_TABS.flat_map { |key, label| [ [ label, key ], *(instance_service_tabs.map { [ _1.tab_title, _1.name ] } if key == "services") ] }
      .map { |label, key| [ label, instance_path(@instance, tab: key), key == current, needing[key] ] }
  end

  # "60 GB in 2 disks", or nil while the system disk's size isn't known.
  def instance_disks_words
    return unless @instance.disk_gb

    volumes = Volume.current.where(tenant: @instance.tenant, instance_name: @instance.name).map(&:size_gb)
    return "#{@instance.disk_gb} GB disk" if volumes.empty?

    volumes.all? ? "#{@instance.disk_gb + volumes.sum} GB in #{volumes.size + 1} disks" : "#{@instance.disk_gb} GB and #{pluralize(volumes.size, 'volume')}"
  end

  # What it runs and how old its image is, or the system vSphere names for one that isn't from an image.
  def instance_system_fact
    return instance_system(@instance, { @instance.ovf_path => @instance.image }, newer: rebuild_up_to_date?(@instance, @rebuild || RebuildRequest.new(instance: @instance)) == false) if ImageFamilies[@instance.family]

    @instance.os || "Unknown"
  end

  # The network its tenant has, or the legacy /24 it is on.
  def instance_network_fact(instance)
    if Tenant.placed?(instance)
      tenant = Tenant.by_key(instance.tenant)
      return "#{tenant&.posture.to_s.capitalize} network" unless tenant&.several_rails?

      return tenant.rail_of(instance)&.then { "#{_1.label} rail" } || "Its rail isn't read yet"
    end

    instance_network(instance, ChangeRequest.generated_values(instance))
  end

  # One of the Overview's Health rows. level: :ok, :warn, :fail or :none (nothing known, or nothing to say). path: where
  # its detail is, or nil; id: its name's, which links lead to.
  # nights: whether the last nights' backups go beside it.
  Health = Data.define(:key, :icon, :label, :words, :level, :path, :id, :nights) do
    def initialize(id: nil, nights: false, **rest) = super

    def color = { ok: :grn, warn: :amb, fail: :red, none: :gry }.fetch(level)

    def needs_you? = %i[warn fail].include?(level)
  end

  # The Health card's rows: Backups only where there is a database or a policy, Fleet agent only where it is installed. Of
  # one stopped from the console it is what was last known, in grey (INSTANCE-POWER; mockup power-stopped.html).
  def instance_health(checking:)
    configuration, services, disk = instance_signals(@instance, planning: @planning, checking:, sources: instance_sources)
    row = instance_sources.services[instance_key]
    rows = [ backups_health(row), disks_health(disk), services_health(services, checking), (agent_health if fleet_agent_listed?(row)), configuration_health(configuration) ].compact
    @instance.stopped_here? ? rows.map { _1.level == :ok ? _1.with(level: :none) : _1 } : rows
  end

  # When Health was read. Of one stopped from the console, the last look at it from before.
  def instance_health_read
    return (safe_join([ "Read ", time_ago(@instance.observed_at) ]) if @instance.observed_at) unless @instance.stopped_here?

    looks = [ instance_sources.service_checks[instance_key]&.checked_at, instance_sources.backup_checks[instance_key]&.checked_at, *instance_disk_series.values.compact.map { _1.latest.taken_at } ]
    safe_join([ "Last read ", time_ago(looks.compact.select { _1 <= @instance.stopped_at }.max || @instance.stopped_at), ", before it stopped" ])
  end

  # The last 14 nights' backups, from what the console recorded.
  def instance_backup_nights = (@instance_backup_nights ||= BackupNights.new(@instance, zone: Current.zone))

  # Each disk that is watched: [ its name, how full in percent or nil, its fill's level ].
  def instance_fills
    instance_disk_series.map do |mount, series|
      latest = series&.latest
      percent = (latest.bytes * 100.0 / latest.capacity).round if latest&.capacity.to_i.positive?
      [ mount == "/" ? "System" : mount.delete_prefix("/srv/"), percent, ({ warn: :warm, fail: :hot }[disk_signal([ series ], [ mount ]).level] || (:was if @instance.stopped_here?) if percent) ]
    end
  end

  # The names of the services on it, as their cards have them.
  def instance_service_names = instance_marketplace.cards.select(&:installed_group?).map { _1.entry.title }

  # Its newest changes, as Activity has them.
  RECENT_CHANGES = 4
  def instance_recent_changes
    ChangePage.for(ChangeList.new({ instance: instance_key.join("/") }).scope.order(created_at: :desc, id: :desc).limit(RECENT_CHANGES).to_a)
  end

  def instance_key = [ @instance.tenant, @instance.name ]

  # What came of a change unless it is done, when, and whose it is.
  def recent_change_words(page)
    return "Waiting for you" if page.change.waiting_for_approval?

    lead = page.status.last unless page.status.first == "ok"
    safe_join([ lead, recent_time(page.change.created_at), page.change.requested_by_label ].compact, ", ")
  end

  def instance_drift_shown? = !@instance.in_state || !@instance.in_git || @instance.drift.any?

  private

  # Each watched mount with its sizes, or nil for one that isn't measured.
  def instance_disk_series
    series = instance_sources.sizes.fetch(instance_key, []).select { _1.kind == "filesystem" }.index_by(&:subject)
    SizeSample.monitored(instance_sources.volume_mounts.fetch(instance_key, [])).to_h { [ _1, series[_1] ] }
  end

  def backups_health(row)
    make = ->(words, level) { Health.new(key: :backups, icon: :history, label: "Backups", words:, level:, path: instance_path(@instance, tab: "postgres", anchor: "backups"), nights: row&.backup_policy? || false) }
    return make.("Its database isn't copied anywhere", :warn) if row&.unprotected_database?
    return unless row&.backup_policy?

    check = instance_sources.backup_checks[instance_key]
    return make.("Not checked yet", :none) unless check

    ago = time_ago(check.last_backup_at) if check.last_backup_at
    return make.(safe_join([ "Last one", ago ].compact, " "), :none) if check.checked_again_soon?(@instance)

    value, level = InstancesHelper::BACKUP_REASONS[check.state]
    return make.(ago ? safe_join([ value, ", last one ", ago ]) : value, level) if value
    return make.("Restore test failed", :fail) if BackupCheck.latest(*instance_key, "restore_test")&.state == "failed"

    make.(ago ? safe_join([ "Last one ", ago ]) : "As they should be", :ok)
  end

  def disks_health(signal)
    soonest = instance_disk_series.values.compact.filter_map(&:full_at).min
    words = case signal.level
    when :ok then soonest&.before?(1.year.from_now) ? "Not full before #{local_time_words(soonest, :month)}" : "Enough room"
    when :none then signal.subject ? signal.detail : "Not measured yet"
    else [ signal.words, (signal.detail.downcase_first if signal.level == :fail) ].compact.join(", ")
    end
    Health.new(key: :disks, icon: :disks, label: "Disks", words:, level: signal.level, path: instance_path(@instance, tab: "disks"))
  end

  # What the services check found; the backups and the fleet agent, which the Services signal sums up too, have rows of
  # their own.
  def services_health(signal, checking)
    row = instance_sources.services[instance_key]
    reason = signal.reasons.find { _1.cause == :check }
    words, level = if reason then [ safe_join([ reason.level == :fail ? "Check failed " : "#{reason.value}, checked ", time_ago(reason.at) ]), reason.level ]
    elsif !row&.any? || row.state == "edited" then [ signal.value == "None" ? "None installed" : signal.value, signal.level ]
    elsif checking then [ "Checking now", :none ]
    elsif (check = instance_sources.service_checks[instance_key]) then [ @instance.stopped_here? ? "As they should be" : safe_join([ "As they should be, checked ", time_ago(check.checked_at) ]), :ok ]
    else [ "Not checked yet", :none ]
    end
    Health.new(key: :services, icon: :services, label: "Services", words:, level:, path: instance_path(@instance, tab: "services"))
  end

  def agent_health
    level = InstancesHelper::AGENT_STATUS.fetch(instance_fleet_liveness(@instance), :none)
    Health.new(key: :agent, icon: :pulse, label: "Fleet agent", words: fleet_liveness_words(@instance), level:, path: instance_path(@instance, tab: "services"), id: "agent_heading")
  end

  # In step, it opens the plan that read it; else its detail, under the card.
  def configuration_health(signal)
    words, level = if signal.level == :warn then [ signal.value, :warn ]
    elsif @instance.observed_at.nil? then [ "Not read yet", :none ]
    else [ "Nothing changed outside the console", :ok ]
    end
    path = instance_drift_shown? ? instance_path(@instance, tab: "overview", anchor: "drift_heading") : (run_path(@instance.last_plan_run_id) if @instance.last_plan_run_id)
    Health.new(key: :configuration, icon: level == :warn ? :warning : :check, label: "Configuration", words: @planning ? "#{words}, reading it again now" : words, level:, path:)
  end
end
