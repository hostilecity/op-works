module InstancesHelper
  # Links into fleet-cmdb's dashboard (P1-AGENTS, FR-1.3), or nil while its address isn't set. A host is found by
  # searching fleet-cmdb's fleet list for its hostname, which is the instance's name (cloud-init sets it on new VMs; the
  # VMs from before the console were named so too), so a VM enrolled before the console existed is found the same way.
  # The search matches part of a name or hostname, so the link says "Find" (review R81-2).
  def fleet_cmdb_host_url(instance) = fleet_cmdb_url("/?#{{ q: instance.name }.to_query}")

  # fleet-cmdb's own install and approval guide: the console never shows install commands.
  def fleet_cmdb_install_url = fleet_cmdb_url("/agents/install")

  def fleet_cmdb_url(path)
    base = Rails.configuration.x.console[:fleet_cmdb_dashboard_url].to_s.delete_suffix("/")
    uri = URI.parse(base)
    origin = uri.is_a?(URI::HTTPS) && uri.host.present? && uri.path.blank? && uri.query.nil? && uri.fragment.nil? && uri.userinfo.nil?
    origin ? "#{base}#{path}" : nil
  rescue URI::InvalidURIError
    nil
  end

  # The Agent cell on Instances: provisioned with the agent (with a link to find the host), not, or not declared.
  def instance_agent(instance)
    case instance.fleet_agent
    when true
      url = fleet_cmdb_host_url(instance)
      safe_join([ status(:ok, "With agent"), (tag.div(fleet_cmdb_link("Find in fleet-cmdb", url), class: "text-xs whitespace-nowrap") if url) ].compact)
    when false then "No agent"
    else "—"
    end
  end

  # A link into fleet-cmdb: a new tab, said in words to screen readers rather than only by the arrow (review R81-6).
  def fleet_cmdb_link(text, url)
    link_to(url, class: "text-primary", target: "_blank", rel: "noopener noreferrer") do
      safe_join([ text, " ", tag.span("↗", "aria-hidden": "true"), tag.span(" (opens in a new tab)", class: "sr-only") ])
    end
  end
  def instance_state(instance) = status(*instance_state_of(instance))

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
  INSTANCE_TABS = { "overview" => "Overview", "services" => "Services", "access" => "Access", "backups" => "Backups", "settings" => "Settings" }.freeze
  ACTION_TABS = { "change_services" => "services", "change_access" => "access", "change_backups" => "backups", "resize" => "settings",
                  "retire" => "settings" }.freeze

  def instance_tab = INSTANCE_TABS.key?(params[:tab]) ? params[:tab] : ACTION_TABS.fetch(action_name, "overview")

  def instance_tabs = INSTANCE_TABS.keys

  # One signal on the page's health rail: a one-line state, a level for its mark, and the tab where it is acted on.
  InstanceSignal = Data.define(:label, :value, :detail, :level, :tab, :anchor) do
    def initialize(anchor: nil, **rest) = super
  end

  def instance_signals(instance, planning: false)
    row = InstanceService.for(instance)
    [ configuration_signal(instance, planning), backups_signal(instance, row), services_signal(instance, row), agent_signal(instance), disk_signal(instance) ]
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

  def backups_signal(instance, row)
    return InstanceSignal.new(label: "Backups", value: "No policy", detail: "Not backed up", level: :none, tab: "backups") unless row&.backup_policy?

    check = BackupCheck.latest(instance.project, instance.name, "status")
    return InstanceSignal.new(label: "Backups", value: "Not checked yet", detail: "Checked daily", level: :none, tab: "backups") unless check

    value = { "ok" => "Up to date", "waiting" => "Waiting", "problem" => "Problem", "failed" => "Check failed" }.fetch(check.state)
    InstanceSignal.new(label: "Backups", value:, detail: "Checked #{time_ago_in_words(check.checked_at)} ago", level: BackupsHelper::KINDS.fetch(check.state), tab: "backups")
  end

  def services_signal(instance, row)
    return InstanceSignal.new(label: "Services", value: "Not recorded", detail: "The next plan records them", level: :none, tab: "services") if row.nil?
    return InstanceSignal.new(label: "Services", value: "Edited by hand", detail: "Not the console's file", level: :warn, tab: "services") if row.state == "edited"
    return InstanceSignal.new(label: "Services", value: "None", detail: "No services on main", level: :none, tab: "services") unless row.any?

    count = pluralize(row.services.size, "service")
    check = ServiceCheck.latest_for(instance)
    return InstanceSignal.new(label: "Services", value: count, detail: "Not checked yet", level: :none, tab: "services") unless check

    value, level = case check.state
    when "in_sync" then [ "#{count}, in sync", :ok ]
    when "drifted" then [ "#{pluralize(check.changed_tasks, 'task')} would change", :warn ]
    else [ "Check failed", :fail ]
    end
    InstanceSignal.new(label: "Services", value:, detail: "Checked #{time_ago_in_words(check.checked_at)} ago", level:, tab: "services")
  end

  def agent_signal(instance)
    value, level, detail = case instance.fleet_agent
    when true then [ "Provisioned", :ok, "Liveness is in fleet-cmdb" ]
    when false then [ "No agent", :none, "Provisioned without it" ]
    else [ "Unknown", :none, "Not declared in its file" ]
    end
    InstanceSignal.new(label: "Fleet agent", value:, detail:, level:, tab: "overview", anchor: "agent_heading")
  end

  # The filesystem that fills soonest, else the root, else the fullest; only one measured within STALE_AFTER is current.
  def disk_signal(instance)
    disks = SizeSample.series_for(instance.project, instance.name).select { _1.kind == "filesystem" && _1.latest.capacity.to_i.positive? }
    filling = disks.select { _1.full_at && _1.full_at < Time.current + SizeSample::ALERT_WITHIN }
    disk = filling.min_by(&:full_at) || disks.find { _1.subject == "/" } || disks.max_by { _1.latest.bytes.to_f / _1.latest.capacity }
    return InstanceSignal.new(label: "Disk", value: "Not measured", detail: "Read daily over SSH", level: :none, tab: "services") unless disk

    percent = (disk.latest.bytes * 100.0 / disk.latest.capacity).round
    name = disk.subject == "/" ? "" : " of #{disk.subject}"
    if disk.latest.taken_at < Time.current - SizeSample::STALE_AFTER
      return InstanceSignal.new(label: "Disk", value: "#{percent}% used#{name}", detail: "Last read #{time_ago_in_words(disk.latest.taken_at)} ago", level: :none,
                                tab: "services", anchor: "sizes_heading")
    end

    level = if filling.include?(disk) then :fail
    elsif percent >= 80 then :warn
    else :ok
    end
    detail = level == :fail ? "Fills by #{disk.full_at.utc.to_date.to_fs(:long)}" : "#{number_to_human_size(disk.latest.bytes)} of #{number_to_human_size(disk.latest.capacity)}"
    InstanceSignal.new(label: "Disk", value: "#{percent}% used#{name}", detail:, level:, tab: "services", anchor: "sizes_heading")
  end
end
