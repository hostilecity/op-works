# What needs the owner (TOPBAR-BELL, OVERVIEW-V2, FR-1.4, FR-S.6; mockups topbar-bell.html, topbar-bell-empty.html,
# overview-v2.html): the top bar's bell and the Overview's list, from this one source, so they count the same. It is what
# waits on him now, read on each page load from what the console already records. Nothing is stored or marked read: an item goes
# once what caused it is dealt with. Every tenant's items, each saying its tenant (a legacy one with its Legacy tag). One query for each source, however
# many items; no worker calls, no Terraform, nothing read from GitHub or Fleet Security.
module NeedsYouHelper
  # Failed runs of these job types aren't listed: per-instance checks show under Backups and Instances, and integration
  # checks and image builds already raise an Alert that mails the owner.
  QUIET_JOB_TYPES = %w[service_check backup_check size_check restore_test integration_check image_build postgres_read].freeze

  # One thing that needs the owner. level: :warn, :fail or :wait (a change waiting, which is neither); title: the bold
  # line; tenant: whose it is (a tenant's key, or a system root), or nil; detail: the line under it, or nil; href: where
  # it's acted on; action: the link's words beside it. brief: the Overview's [title, line under it, link's words], where
  # it says less than the bell.
  Item = Data.define(:level, :title, :tenant, :detail, :href, :action, :brief) do
    def initialize(tenant: nil, detail: nil, brief: nil, **rest) = super
  end

  Group = Data.define(:key, :title, :items)

  NeedsYou = Data.define(:groups) do
    def count = groups.sum { _1.items.size }

    def empty? = groups.empty?

    # The Overview's order: failures, then approvals, then what can wait; within each, the bell's.
    def by_urgency = groups.flat_map(&:items).each_with_index.sort_by { |item, i| [ %i[fail wait warn].index(item.level), i ] }.map(&:first)
  end

  # Built once a request: the top bar renders it, and nothing caches it across requests, so it stays live.
  def needs_you
    @needs_you ||= begin
      waiting = ChangeRequest.waiting.includes(:plan_run).order(:id).to_a
      groups = [
        Group.new(key: "worker", title: "The console", items: needs_you_worker),
        Group.new(key: "wait", title: "Waiting for your approval", items: waiting.sort_by { [ needs_you_plan_ready_at(_1), _1.id ] }.map { needs_you_waiting_item(_1) }),
        Group.new(key: "tenant", title: "Tenant waiting for you", items: needs_you_tenants),
        Group.new(key: "apply", title: "Needs attention", items: needs_you_changes),
        Group.new(key: "runs", title: "Checks and backups that failed", items: needs_you_failed_runs),
        *needs_you_instance_groups,
        Group.new(key: "keys", title: "SSH keys", items: needs_you_keys),
        Group.new(key: "systems", title: "Support that ends", items: needs_you_systems)
      ]
      NeedsYou.new(groups: groups.reject { _1.items.empty? })
    end
  end

  # "9 items", "1 item" or "Nothing".
  def needs_you_count(count) = count.zero? ? "Nothing" : pluralize(count, "item")

  # A mark for an item's level, with its level in words for screen readers when it's a warning or a failure.
  def needs_you_mark(level)
    css, name = OverviewHelper::OVERVIEW_MARKS.fetch(level)
    tag.span(safe_join([ icon(name.to_sym, size: 16), needs_you_level_words(level) ].compact), class: "bell-mark #{css}")
  end

  def needs_you_level_words(level) = { warn: "Warning: ", fail: "Failure: " }[level]&.then { tag.span(_1, class: "sr-only") }

  # Without its worker nothing is checked, applied or mailed, so it comes before all else (QA-WORKER-DOWN). A deploy doesn't
  # raise it: Kamal starts the new worker before it stops the old one, and each beats every minute.
  def needs_you_worker_down?
    return @needs_you_worker_down if defined?(@needs_you_worker_down)

    @needs_you_worker_down = !Heartbeat.at("worker")&.after?(HealthController::WORKER_STALE_AFTER.ago)
  end

  private

  def needs_you_worker
    return [] unless needs_you_worker_down?

    instance = needs_you_instances.find { MoveRequest.console_vm?(_1) }
    [ Item.new(level: :fail, title: "The console's worker isn't running", detail: "Nothing runs until you start it on the console's instance",
               href: instance ? instance_path(instance) : instances_path, action: "Open") ]
  end

  # A tenant with a step only the owner can take (TenantsList.by_hand): mostly an interface that OPNsense refused to assign
  # (ADR 0021 section 5's fallback), which he assigns and enters on the tenant's page (PROJECT-PAGES).
  def needs_you_tenants
    needs_you_by_hand.map do |tenant, (step, target, why)|
      assign = target == :assign
      Item.new(level: :warn, title: "Tenant #{tenant.name}: #{assign ? "assign #{(tenant.all_rails.find { _1.state == "awaiting_assignment" } || tenant.rail).interface_name} by hand" : step.downcase_first}", tenant: tenant.key,
               detail: assign ? "OPNsense refused the assignment" : why, href: assign ? tenant_path(tenant.name, anchor: "assign") : tenant_path(tenant.name, tab: "settings", anchor: "delete"), action: assign ? "Assign" : "Open",
               brief: assign ? [ "Finish setting up #{tenant.name}", "Its network interface needs you", "Assign" ] : [ why ? "Tenant #{tenant.name}: #{step.downcase_first}" : "Tenant #{tenant.name} waits for you", why || step, "Open" ])
    end + needs_you_unprepared + needs_you_rails
  end

  # A rail that isn't ready beside others, and that nothing goes on with (rails-half.html).
  def needs_you_rails
    Tenant.networked.where(state: "ready", railed: true).includes(:rails).order(:key).flat_map do |tenant|
      dropping = tenant.dropping_rails.select { RailDrop.new(tenant:, rail: _1).stopped? }.map do |rail|
        Item.new(level: :warn, title: "Tenant #{tenant.name}: finish dropping its #{rail.posture} rail", tenant: tenant.key, href: tenant_path(tenant.name, anchor: "rail_#{rail.posture}"), action: "Open",
                 brief: [ "Finish dropping #{tenant.name}'s #{rail.posture} rail", "It stopped partway", "Open" ])
      end
      dropping + (tenant.stuck_rails.map(&:posture) & tenant.waiting_rails.map(&:posture)).map do |posture|
        Item.new(level: :warn, title: "Tenant #{tenant.name}: its #{posture} rail isn't ready", tenant: tenant.key, href: tenant_path(tenant.name, anchor: "rail_#{posture}"), action: "Open",
                 brief: [ "Finish setting up #{tenant.name}", "Its #{posture} rail isn't ready", "Open" ])
      end
    end
  end

  # A rotation of the console's key that doesn't go on by itself (SSH-KEYS).
  def needs_you_keys
    stuck = ConsoleKeyRotation.current&.note or return []
    [ Item.new(level: :warn, title: "Rotating the console's SSH key is stuck", detail: stuck, href: ssh_keys_path, action: "Open") ]
  end

  # A system that instances run and whose support ends soon or has ended, once for all of them (UBI-REQUEST; owner,
  # 2026-12-27; mockup ubi-support-overview.html).
  def needs_you_systems
    running = needs_you_instances.group_by { ImageFamilies[_1.family] }
    ImageFamilies.all.values.select { running.key?(_1) && _1.support_warning }.map do |family|
      names = running.fetch(family).map(&:name)
      Item.new(level: family.supported? ? :warn : :fail, title: "Support for #{family.label} #{family.support_warning}", detail: needs_you_names_of(names), href: instances_path(os: family.key), action: names.one? ? "See it" : "See them")
    end
  end

  # As Tenants says it: Not ready yet.
  def needs_you_unprepared
    Tenant.networked.where(state: "ready", root_written: false).includes(:root_change_request).order(:key).select(&:unprepared?).map do |tenant|
      Item.new(level: :warn, title: "Tenant #{tenant.name}: prepare it for instances", tenant: tenant.key, href: tenant_path(tenant.name, anchor: "root_heading"), action: "Open",
               brief: [ "Tenant #{tenant.name} isn't ready yet", "Prepare it for instances", "Open" ])
    end
  end

  def needs_you_by_hand
    @needs_you_by_hand ||= Tenant.networked.where.not(state: "ready").includes(:change_request, :assign_change_request, :delete_change_request).order(:key).filter_map { |tenant| (step = TenantsList.by_hand(tenant)) && step[1] != :other && [ tenant, step ] }
  end

  # When the change's plan was ready: its plan run's end, or, without one, when the change last changed. The waiting
  # group is ordered by it, oldest first.
  def needs_you_plan_ready_at(change) = change.plan_run&.finished_at || change.updated_at

  def needs_you_waiting_item(change)
    page = ChangePage.new(change)
    needs_you_change_item(change, page:, level: :wait, detail: with_times("ready since %s", local_time(needs_you_plan_ready_at(change))), action: "Review", brief: [ page.title.now, change_place(page), "Review" ])
  end

  # A change under its page's title and tenant (ChangePage).
  def needs_you_change_item(change, page: ChangePage.new(change), **)
    Item.new(title: page.title.now, tenant: page.tenant || change.root, href: change_request_path(change), **)
  end

  # Every change whose page says it needs attention (owner, 2026-12-22), oldest first: one that failed, to try again or
  # resume, and an applied one whose follow-up failed or never started, or whose host isn't retired in Fleet Security. It
  # goes when its page says it is settled. A tenant that waits for its interface has its own item, above.
  def needs_you_changes
    ChangePage.needing_attention.reject { needs_you_assignment?(_1.change.tenant_key) && (_1.stopped || _1.unanswered?) }.map do |page|
      change = page.change
      detail, action = if change.failed? then [ cut_sentence(page.because, 160), change.resume? ? "Resume" : page.unanswered? ? "Look into it" : "Try again" ] else [ page.trouble, "Look into it" ] end
      needs_you_change_item(change, page:, level: :fail, detail: with_times("%s: %s", local_time(page.troubled_at), with_local_times(detail)), action:, brief: [ page.trouble, page.cause&.sentence&.delete_suffix(".") || change_place(page), "Look into it" ])
    end
  end

  # Whether the tenant has an item of its own, which speaks for its interface's failed runs too.
  def needs_you_assignment?(key) = needs_you_by_hand.any? { |tenant, _| tenant.key == key }

  # A later run of the same job type supersedes a failed one, whatever its outcome: with the same parameters, or, for a
  # restore, of the same instance (its database, target and time are the owner's choice each time).
  SUPERSEDED = <<~SQL.squish.freeze
    EXISTS (SELECT 1 FROM runs later WHERE later.job_type = runs.job_type AND later.id > runs.id
            AND (later.parameters = runs.parameters
                 OR (runs.job_type = 'restore' AND later.root = runs.root AND later.parameters->>'instance' = runs.parameters->>'instance')))
  SQL
  # Failed runs not yet superseded, newest first, that no change speaks for, each once: a failed run nobody ran again since
  # is here or is its change's item, unless what it was for is gone or was made again after it. One naming a change is
  # that change's, but for the stop after one (INSTANCE-POWER): the change is done, and its instance is on.
  # Failed drift checks of several tenants are one, as one cause mostly stops them all.
  def needs_you_failed_runs
    runs = needs_you_apart(needs_you_unanswered_runs)
    checks = runs.select { _1.job_type == "plan" }
    return runs.map { needs_you_run_item(_1) } unless checks.many?

    all = Item.new(level: :fail, title: "Couldn't check #{checks.size} tenants for drift", detail: needs_you_names_of(checks.map { Tenants::Roots.label(_1.root) }.sort),
                   href: other_activity_path(type: "plan", state: "failed"), action: "See them")
    [ all, *(runs - checks).map { needs_you_run_item(_1) } ]
  end

  def needs_you_run_item(run)
    title = RunTitle.new(run, change: nil, failure: nil).to_s
    # A stop or start says itself why, and its instance's page has Retry.
    if run.job_type == "power" && (instance = needs_you_instances.find { [ _1.tenant, _1.name ] == [ run.root, run.parameters["instance"] ] })
      words = Power.new(run).words
      return Item.new(level: :fail, title:, tenant: run.root, detail: words, href: instance_path(instance), action: "Look into it", brief: [ title, words, "Look into it" ])
    end
    why = run.job_type == "alias_sync" ? OpnsenseAlias.why_failed(run) : run.why&.sentence&.delete_suffix(".") || run.failure_text
    # OPNsense's own name keeps its capitals.
    Item.new(level: :fail, title:, tenant: run.root, detail: with_times("%s, %s; not run again since", with_local_times(run.why || why.start_with?("OPNsense") ? why : why.downcase_first), local_time(run.finished_at || run.updated_at)), href: run_path(run), action: "Look into it",
             brief: [ title, why.upcase_first, "Look into it" ])
  end

  # "a, b and c", or the first three and how many more.
  def needs_you_names_of(names) = names.size > 3 ? "#{names.first(3).join(', ')} and #{names.size - 3} more" : names.to_sentence

  # A run naming an instance that's gone from main, or a root no longer the console's, has nothing left to act on. One whose
  # instance was renamed since is that instance's still (INSTANCE-RENAME), and is superseded by a later run of its new name.
  def needs_you_unanswered_runs
    Run.where(state: "failed").where.not(job_type: QUIET_JOB_TYPES).where("runs.job_type = 'power' OR NOT runs.parameters ? 'change_request'")
       .where("runs.parameters->>'instance' IN (?) OR NOT #{SUPERSEDED}", needs_you_names.renames.map(&:from)).where("runs.root IS NULL OR runs.root IN (?)", [ *Tenants::Roots.tenants, *Tenants::Roots::SYSTEM ])
       .order(id: :desc).to_a.reject { |run| run.parameters.key?("instance") && needs_you_answered?(run) }
  end

  def needs_you_names = (@needs_you_names ||= InstanceNames.new)

  # Whether its instance is gone, one of its name was made since, or a later run of the instance did its work, under
  # whichever name it had by then.
  def needs_you_answered?(run)
    name = run.parameters["instance"]
    now = [ run.root, needs_you_names.now(run.root, name, since: run.created_at) ]
    instance = needs_you_instances.find { [ _1.tenant, _1.name ] == now }
    return true if instance.nil? || needs_you_made[instance.instance_file]&.after?(run.created_at)
    # A stop or start is, once the instance is as asked or another has been asked for since: as its page says it.
    return true if run.job_type == "power" && Power.shown(instance)&.run != run
    # What ran on it since it was stopped fails only because it is off, but for a start: someone wants it on.
    return true if run.job_type != "power" && instance.stopped_here? && run.finished_at&.after?(instance.stopped_at)
    return false unless needs_you_names.renames.any? { _1.from == name } # SQL has looked already

    Run.where(job_type: run.job_type, root: run.root, id: (run.id + 1)..).any? do |later|
      later.parameters["instance"] == needs_you_names.now(run.root, name, since: run.created_at, at: later.created_at) &&
        (run.job_type == "restore" || later.parameters.except("instance") == run.parameters.except("instance"))
    end
  end

  # When the request that made each instance was merged, by its file: one made again under an old name takes over the old
  # one's row, and with it its name's runs.
  def needs_you_made = (@needs_you_made ||= ChangeRequest.where(kind: "request").where.not(merged_at: nil).group(:target_path).maximum(:merged_at))

  # Without those that a change's step came to, or that were run again as part of one.
  def needs_you_apart(runs)
    follow = runs.select { ChangeStep::FOLLOWS.value?(_1.job_type) }
    return runs if follow.empty?

    changes = ChangeSteps.changes_of(follow)
    pages = ChangePage.for(changes.values.uniq).index_by { _1.change.id }
    runs.reject { |run| changes[run.id] ? !pages[changes[run.id].id].steps.apart?(run) : run.job_type.in?(%w[tenant_assign tenant_unassign]) && needs_you_assignment?(run.root) }
  end

  # What can be wrong with an instance: what one says, and what several say, which share a row (OVERVIEW-V2). list: where
  # several are listed, as Instances' Show, :all of it, or :disks; action: the Overview's link for one, when it is more than to look into it.
  Trouble = Data.define(:group, :one, :several, :list, :action) do
    def initialize(list: "attention", action: nil, **rest) = super
  end
  TROUBLES = {
    backup_none: Trouble.new(group: "backups", one: "%s has no backup", several: "%d databases have no backup", list: :all, action: "Set up"),
    backup_waiting: Trouble.new(group: "backups", one: "%s has no backup yet", several: "%d databases have no backup yet"),
    backup_problem: Trouble.new(group: "backups", one: "Backups of %s need attention", several: "Backups of %d instances need attention"),
    backup_failed: Trouble.new(group: "backups", one: "Backup check of %s failed", several: "%d backup checks failed"),
    restore_failed: Trouble.new(group: "backups", one: "Restore test of %s failed", several: "%d restore tests failed", list: :all),
    stopped: Trouble.new(group: "instances", one: "%s is off", several: "%d instances are off", list: "stopped"),
    suspended: Trouble.new(group: "instances", one: "%s is suspended", several: "%d instances are suspended"),
    unknown: Trouble.new(group: "instances", one: "%s's state isn't known", several: "The state of %d instances isn't known"),
    not_created: Trouble.new(group: "instances", one: "%s isn't created yet", several: "%d instances aren't created yet"),
    not_in_git: Trouble.new(group: "instances", one: "%s isn't in git any more", several: "%d instances aren't in git any more"),
    unread: Trouble.new(group: "instances", one: "%s hasn't been read lately", several: "%d instances haven't been read lately", list: :all),
    drifted: Trouble.new(group: "instances", one: "%s was changed outside the console", several: "%d instances were changed outside the console"),
    unapplied: Trouble.new(group: "instances", one: "%s isn't as it should be", several: "%d instances aren't as they should be"),
    disk_filling: Trouble.new(group: "instances", one: "%s is almost out of disk", several: "%d instances are almost out of disk", list: :disks, action: "Grow"),
    disk_full: Trouble.new(group: "instances", one: "%s's disk is filling up", several: "%d instances' disks are filling up", list: :disks, action: "Grow"),
    services_edited: Trouble.new(group: "instances", one: "%s's services were edited by hand", several: "The services of %d instances were edited by hand"),
    services_failed: Trouble.new(group: "instances", one: "%s's services couldn't be checked", several: "The services of %d instances couldn't be checked"),
    services_drifted: Trouble.new(group: "instances", one: "%s's services are out of step", several: "The services of %d instances are out of step"),
    agent_offline: Trouble.new(group: "instances", one: "%s's fleet agent is offline", several: "%d fleet agents are offline"),
    agent_stale: Trouble.new(group: "instances", one: "%s's fleet agent hasn't reported lately", several: "%d fleet agents haven't reported lately")
  }.freeze
  # One instance with one of them: level; detail: what more to say of it; href: where it is acted on.
  Found = Data.define(:kind, :level, :instance, :detail, :href)

  STATE_TROUBLES = { "Stopped" => :stopped, "Suspended" => :suspended, "Unknown" => :unknown, "Not created yet" => :not_created, "Not in git" => :not_in_git }.freeze
  BACKUP_TROUBLES = { "waiting" => :backup_waiting, "problem" => :backup_problem, "failed" => :backup_failed }.freeze

  # Every current instance with its signals, read once for all of this.
  def needs_you_instances = (@needs_you_instances ||= Instance.current.order(:name, :tenant).to_a)

  def needs_you_sources = (@needs_you_sources ||= instance_signal_sources(needs_you_instances, disks_only: true))

  def needs_you_rows = (@needs_you_rows ||= instance_rows(needs_you_instances, sources: needs_you_sources))

  # Every trouble of every instance (Found); an instance's own page shows its own.
  def needs_you_troubles = (@needs_you_troubles ||= needs_you_backups + needs_you_rows.flat_map { needs_you_row_troubles(_1) })

  # Backups and Instances needing attention: a row for each trouble, whoever has it.
  def needs_you_instance_groups
    found = needs_you_troubles.group_by { [ _1.kind, _1.level ] }
    items = TROUBLES.keys.flat_map { |kind| %i[fail warn].filter_map { |level| found[[ kind, level ]]&.then { |all| [ TROUBLES.fetch(kind).group, needs_you_trouble_item(kind, all) ] } } }
    grouped = items.group_by(&:first).transform_values { |all| all.map(&:last) }
    [ Group.new(key: "backups", title: "Backups", items: grouped.fetch("backups", [])), Group.new(key: "instances", title: "Instances needing attention", items: grouped.fetch("instances", [])) ]
  end

  def needs_you_trouble_item(kind, all)
    trouble = TROUBLES.fetch(kind)
    first = all.first
    if all.many?
      names = all.map { _1.instance.name }
      # Every name when no list shows just them.
      return Item.new(level: first.level, title: format(trouble.several, all.size), detail: trouble.list == :all ? names.to_sentence : needs_you_names_of(names), href: needs_you_list_path(trouble.list), action: "See them")
    end

    title = format(trouble.one, first.instance.name)
    Item.new(level: first.level, title:, tenant: first.instance.tenant, detail: first.detail, href: first.href, action: trouble.action || "Look into it",
             brief: [ title, first.detail || Tenants::Roots.label(first.instance.tenant), trouble.action || "Look into it" ])
  end

  def needs_you_list_path(list) = { all: instances_path, disks: disks_path(show: "full") }.fetch(list) { instances_path(show: list) }

  # Each instance's backups: a policy's latest check and restore test, or a database that has no policy. Of one stopped from
  # the console only the last: what was found before it stopped waits until it is started (INSTANCE-POWER).
  def needs_you_backups
    tests = BackupCheck.latest_by_instance("restore_test", tenants: needs_you_instances.map(&:tenant).uniq, names: needs_you_instances.map(&:name).uniq)
    needs_you_instances.flat_map do |instance|
      key = [ instance.tenant, instance.name ]
      row = needs_you_sources.services[key]
      found = ->(kind, level, detail) { Found.new(kind:, level:, instance:, detail:, href: instance_path(instance, tab: "postgres", anchor: "backups")) }
      next [ found.(:backup_none, :warn, "Its database isn't copied anywhere") ] if row&.unprotected_database?
      next [] if instance.stopped_here? || !row&.backup_policy?

      check, test = needs_you_sources.backup_checks[key], tests[key]
      check = nil if check&.checked_again_soon?(instance)
      said = ->(of) { safe_join([ with_local_times(of.summary.presence&.delete_suffix(".")), local_time(of.checked_at) ].compact, ", ") }
      [ (found.(BACKUP_TROUBLES.fetch(check.state), BackupsHelper::KINDS.fetch(check.state), said.(check)) if BACKUP_TROUBLES.key?(check&.state)),
        (found.(:restore_failed, :fail, said.(test)) if test&.state == "failed") ].compact
    end
  end

  # What a row of Instances needs attention for, but its backups, which are above.
  # One stopped from the console is as someone wanted it (INSTANCE-POWER).
  def needs_you_row_troubles(row)
    state = STATE_TROUBLES[row.state.last] unless row.instance.stopped_here?
    found = row.chips.flat_map { needs_you_signal_troubles(row, _1, state) }
    found.unshift(Found.new(kind: state, level: row.state.first, instance: row.instance, detail: nil, href: instance_path(row.instance))) if state
    read = row.instance.observed_at
    found.unshift(Found.new(kind: :unread, level: :warn, instance: row.instance, detail: "Last read #{time_ago_in_words(read)} ago", href: instance_path(row.instance))) if read&.before?(TenantsList::STALE_AFTER.ago)
    found
  end

  def needs_you_signal_troubles(row, signal, state)
    return signal.reasons.reject { _1.cause == :backups }.map { needs_you_found(row, _1, needs_you_reason_kind(_1), (_1.value unless _1.cause == :agent)) } if signal.reasons.any?

    case signal.label
    when "Configuration" then state.in?(%i[not_created not_in_git]) ? [] : [ needs_you_found(row, signal, changed_outside?(row.instance.drift) ? :drifted : :unapplied, signal.value) ]
    when "Disk" then [ needs_you_found(row, signal, signal.level == :fail ? :disk_filling : :disk_full, "#{signal.value}, #{signal.detail.downcase_first}") ]
    else [ needs_you_found(row, signal, :services_edited, signal.detail) ]
    end
  end

  def needs_you_reason_kind(reason)
    failed = reason.level == :fail
    reason.cause == :agent ? (failed ? :agent_offline : :agent_stale) : (failed ? :services_failed : :services_drifted)
  end

  def needs_you_found(row, signal, kind, detail) = Found.new(kind:, level: signal.level, instance: row.instance, detail:, href: instance_signal_path(row.instance, signal))

  # What keeps the Overview from saying that everything is running well, or nil: the names of the instances that something
  # hasn't been checked on, ever or lately.
  def needs_you_unchecked
    old = ->(time, after = TenantsList::STALE_AFTER) { time.nil? || time < after.ago }
    needs_you_rows.reject { _1.instance.stopped_here? }.select do |row|
      key = [ row.instance.tenant, row.instance.name ]
      services = needs_you_sources.services[key]
      measured = needs_you_sources.sizes.fetch(key, []).to_h { [ _1.subject, _1.latest.taken_at ] }
      mounts = SizeSample.monitored(needs_you_sources.volume_mounts.fetch(key, []))
      row.instance.observed_at.nil? || services.nil? || mounts.any? { old.(measured[_1], SizeSample::STALE_AFTER) } ||
        (services.any? && services.state == "generated" && old.(needs_you_sources.service_checks[key]&.checked_at)) || (services.backup_policy? && old.(needs_you_sources.backup_checks[key]&.checked_at))
    end.map { _1.instance.name }.presence
  end

  # Checks whose latest one failed, which the bell leaves to the alerts and to the instances' own signals: what each is
  # called, and what it is of. Only while there is something left to check: a service since removed isn't.
  CHECKS = { "service_check" => "services check", "size_check" => "size check", "backup_check" => "backup check", "postgres_read" => "PostgreSQL read", "image_build" => "image build" }.freeze
  LATER_CHECK = <<~SQL.squish.freeze
    NOT EXISTS (SELECT 1 FROM runs later WHERE later.job_type = runs.job_type AND later.id > runs.id AND later.state IN ('succeeded', 'failed')
                AND later.root IS NOT DISTINCT FROM runs.root AND later.parameters = runs.parameters)
  SQL

  # { "size check" => [ "web-1", "db-1" ] }
  def needs_you_failed_checks
    runs = Run.where(state: "failed", job_type: CHECKS.keys).where(LATER_CHECK).order(:id).to_a
    found = runs.filter_map { |run| needs_you_check_of(run)&.then { [ run.job_type, _1 ] } }
    CHECKS.filter_map { |type, words| found.select { _1.first == type }.map(&:last).uniq.presence&.then { [ words, _1 ] } }.to_h
  end

  # Integrations whose last test failed and that haven't done their work since.
  def needs_you_failed_tests = Integration.all_providers.select { _1.set_up? && _1.last_check_state == "failed" && _1.status != :untested && !_1.worked_since_test? }

  # What a failed check is of, or nil when it has nothing left to say.
  def needs_you_check_of(run)
    return ImageFamilies.enabled.find { _1.key == run.parameters["image"] }&.label if run.job_type == "image_build"
    return if needs_you_answered?(run)

    name = needs_you_names.now(run.root, run.parameters["instance"], since: run.created_at)
    return if needs_you_instances.any? { [ _1.tenant, _1.name ] == [ run.root, name ] && _1.stopped_here? } # none runs until it is started
    return if needs_you_read_at(run.job_type, [ run.root, name ])&.after?(run.created_at)

    services = needs_you_sources.services[[ run.root, name ]]
    name if { "service_check" => services&.any?, "backup_check" => services&.backup_policy?, "postgres_read" => services&.services&.key?("postgres") }.fetch(run.job_type, true)
  end

  # When a check's newest result was recorded, whatever recorded it: installing services checks them too.
  def needs_you_read_at(check, key)
    case check
    when "service_check" then needs_you_sources.service_checks[key]&.checked_at
    when "backup_check" then needs_you_sources.backup_checks[key]&.checked_at
    when "size_check" then needs_you_sources.sizes[key]&.map { _1.latest.taken_at }&.max
    when "postgres_read" then (@needs_you_postgres ||= PostgresRead.pluck(:tenant, :name, :read_at).to_h { |tenant, name, at| [ [ tenant, name ], at ] })[key]
    end
  end
end
