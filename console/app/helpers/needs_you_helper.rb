# The top bar's bell (TOPBAR-BELL, FR-1.4, FR-S.6; mockups topbar-bell.html, topbar-bell-empty.html): what waits on the
# owner now, read on each page load from what the console already records. Nothing is stored or marked read: an item goes
# once what caused it is dealt with. Every tenant's items, each saying its tenant (a legacy one with its Legacy tag). One query for each source, however
# many items; no worker calls, no Terraform, nothing read from GitHub or fleet-cmdb.
module NeedsYouHelper
  # Failed runs of these job types aren't listed: per-instance checks show under Backups and Instances, and integration
  # checks and image builds already raise an Alert that mails the owner.
  QUIET_JOB_TYPES = %w[service_check backup_check size_check restore_test integration_check image_build postgres_read].freeze

  # One thing that needs the owner. level: :warn, :fail or :wait (a change waiting, which is neither); title: the bold
  # line; tenant: whose it is (a tenant's key, or a system root), or nil; detail: the line under it, or nil; chips: [level, words] for an instance; href:
  # where it's acted on; action: the link's words beside it.
  Item = Data.define(:level, :title, :tenant, :detail, :chips, :href, :action) do
    def initialize(tenant: nil, detail: nil, chips: [], **rest) = super
  end

  Group = Data.define(:key, :title, :items)

  NeedsYou = Data.define(:groups) do
    def count = groups.sum { _1.items.size }

    def empty? = groups.empty?
  end

  # Built once a request: the top bar renders it, and nothing caches it across requests, so it stays live.
  def needs_you
    @needs_you ||= begin
      waiting = ChangeRequest.waiting.includes(:plan_run).order(:id).to_a
      groups = [
        Group.new(key: "wait", title: "Waiting for your approval", items: waiting.sort_by { [ needs_you_plan_ready_at(_1), _1.id ] }.map { needs_you_waiting_item(_1) }),
        Group.new(key: "tenant", title: "Tenant waiting for you", items: needs_you_tenants),
        Group.new(key: "apply", title: "Needs attention", items: needs_you_changes),
        Group.new(key: "runs", title: "Other activity that failed", items: needs_you_failed_runs),
        *needs_you_instance_groups
      ]
      NeedsYou.new(groups: groups.reject { _1.items.empty? })
    end
  end

  # "9 items", "1 item" or "Nothing".
  def needs_you_count(count) = count.zero? ? "Nothing" : pluralize(count, "item")

  # A mark for an item's level, with its level in words for screen readers when it's a warning or a failure.
  def needs_you_mark(level)
    mark = if level == :wait
      tag.circle(cx: 12, cy: 12, r: 10, fill: "var(--color-primary)") +
        tag.path(d: "M12 7v5l3 2", fill: "none", stroke: "#fff", "stroke-width": "2.2", "stroke-linecap": "round", "stroke-linejoin": "round")
    else
      status_mark(level)
    end
    safe_join([ tag.svg(mark, class: "bell-mark", width: 16, height: 16, viewBox: "0 0 24 24", "aria-hidden": "true"), needs_you_level_words(level) ].compact)
  end

  def needs_you_level_words(level) = { warn: "Warning: ", fail: "Failure: " }[level]&.then { tag.span(_1, class: "sr-only") }

  private

  # A tenant whose interface OPNsense refused to assign (ADR 0021 section 5's fallback): the owner assigns it by hand and
  # enters its identifier on the tenant's page (PROJECT-PAGES).
  def needs_you_tenants
    needs_you_awaiting.map do |tenant|
      Item.new(level: :warn, title: "Tenant #{tenant.name}: assign #{tenant.interface_name} by hand", tenant: tenant.key,
               detail: "OPNsense refused the assignment", href: tenant_path(tenant.name, anchor: "assign"), action: "Assign")
    end
  end

  # When the change's plan was ready: its plan run's end, or, without one, when the change last changed. The waiting
  # group is ordered by it, oldest first.
  def needs_you_plan_ready_at(change) = change.plan_run&.finished_at || change.updated_at

  def needs_you_waiting_item(change)
    needs_you_change_item(change, level: :wait, detail: "ready since #{clock(needs_you_plan_ready_at(change))}", action: "Review")
  end

  # A change under its page's title and tenant (ChangePage).
  def needs_you_change_item(change, page: ChangePage.new(change), **)
    Item.new(title: page.title.now, tenant: page.tenant || change.root, href: change_request_path(change), **)
  end

  # Every change whose page says it needs attention (owner, 2026-12-22), oldest first: one that failed, to try again or
  # resume, and an applied one whose follow-up failed or never started, or whose host isn't retired in fleet-cmdb. It
  # goes when its page says it is settled. A tenant that waits for its interface has its own item, above.
  def needs_you_changes
    ChangePage.needing_attention.reject { needs_you_assignment?(_1.change.tenant_key) && _1.stopped }.map do |page|
      change = page.change
      detail, action = if change.failed? then [ change.failure.to_s.truncate(160), change.resume? ? "Resume" : "Try again" ] else [ page.trouble, "Open" ] end
      needs_you_change_item(change, page:, level: :fail, detail: "#{clock(page.troubled_at)}: #{detail}", action:)
    end
  end

  def needs_you_assignment?(tenant) = needs_you_awaiting.any? { _1.key == tenant }

  def needs_you_awaiting = (@needs_you_awaiting ||= Tenant.networked.where(state: "awaiting_assignment").order(:key).to_a)

  # A later run of the same job type supersedes a failed one, whatever its outcome: with the same parameters, or, for a
  # restore, of the same instance (its database, target and time are the owner's choice each time).
  SUPERSEDED = <<~SQL.squish.freeze
    EXISTS (SELECT 1 FROM runs later WHERE later.job_type = runs.job_type AND later.id > runs.id
            AND (later.parameters = runs.parameters
                 OR (runs.job_type = 'restore' AND later.root = runs.root AND later.parameters->>'instance' = runs.parameters->>'instance')))
  SQL
  # Failed runs not yet superseded, newest first, that no change speaks for, each once: a failed run nobody ran again since
  # is here or is its change's item, unless what it was for is gone or was made again after it. One naming a change is
  # that change's.
  def needs_you_failed_runs
    needs_you_apart(needs_you_unanswered_runs).map do |run|
      Item.new(level: :fail, title: RunTitle.new(run, change: nil, failure: nil).to_s, tenant: run.root,
               detail: "#{run.failure_text.downcase_first}, #{clock(run.finished_at || run.updated_at)}; not run again since", href: run_path(run), action: "Log")
    end
  end

  # A run naming an instance that's gone from main, or a root no longer the console's, has nothing left to act on. One whose
  # instance was renamed since is that instance's still (INSTANCE-RENAME), and is superseded by a later run of its new name.
  def needs_you_unanswered_runs
    Run.where(state: "failed").where.not(job_type: QUIET_JOB_TYPES).where.not("runs.parameters ? 'change_request'")
       .where("runs.parameters->>'instance' IN (?) OR NOT #{SUPERSEDED}", needs_you_names.renames.map(&:from)).where("runs.root IS NULL OR runs.root IN (?)", [ *Tenants::Roots.tenants, *Tenants::Roots::SYSTEM ])
       .order(id: :desc).to_a.reject { |run| run.parameters.key?("instance") && needs_you_answered?(run) }
  end

  def needs_you_names = (@needs_you_names ||= InstanceNames.new)

  # Whether its instance is gone, or a later run of the instance did its work, under whichever name it had by then.
  def needs_you_answered?(run)
    @needs_you_current ||= Instance.current.pluck(:tenant, :name).to_set
    name = run.parameters["instance"]
    return true unless @needs_you_current.include?([ run.root, needs_you_names.now(run.root, name, since: run.created_at) ])
    return false unless needs_you_names.renames.any? { _1.from == name } # SQL has looked already

    Run.where(job_type: run.job_type, root: run.root, id: (run.id + 1)..).any? do |later|
      later.parameters["instance"] == needs_you_names.now(run.root, name, since: run.created_at, at: later.created_at) &&
        (run.job_type == "restore" || later.parameters.except("instance") == run.parameters.except("instance"))
    end
  end

  # Without those that a change's step came to, or that were run again as part of one.
  def needs_you_apart(runs)
    follow = runs.select { ChangeStep::FOLLOWS.value?(_1.job_type) }
    return runs if follow.empty?

    changes = ChangeSteps.changes_of(follow)
    pages = ChangePage.for(changes.values.uniq).index_by { _1.change.id }
    runs.reject { |run| changes[run.id] ? !pages[changes[run.id].id].steps.apart?(run) : run.job_type == "tenant_assign" && needs_you_assignment?(run.root) }
  end

  BACKUP_TITLES = { "waiting" => "no backup yet", "problem" => "backups need attention", "failed" => "backup check failed" }.freeze

  # Backups and Instances needing attention, from one read of every current instance and its signals.
  def needs_you_instance_groups
    instances = Instance.current.to_a
    sources = instance_signal_sources(instances, disks_only: true)
    restore_tests = BackupCheck.latest_by_instance("restore_test", tenants: instances.map(&:tenant).uniq, names: instances.map(&:name).uniq)
    backups = instances.sort_by { [ _1.name, _1.tenant ] }.flat_map do |instance|
      key = [ instance.tenant, instance.name ]
      next [] unless sources.services[key]&.backup_policy?

      [ sources.backup_checks[key], restore_tests[key] ].compact.filter_map { needs_you_backup_item(instance, _1) }
    end
    attention = instance_rows(instances, sources:).sort_by { [ _1.instance.name, _1.instance.tenant ] }.filter_map { needs_you_instance_item(_1) }
    [ Group.new(key: "backups", title: "Backups", items: backups), Group.new(key: "instances", title: "Instances needing attention", items: attention) ]
  end

  def needs_you_backup_item(instance, check)
    level = check.kind == "restore_test" ? (:fail if check.state == "failed") : BackupsHelper::KINDS.fetch(check.state).presence_in(%i[warn fail])
    return unless level

    title = check.kind == "restore_test" ? "restore test failed" : BACKUP_TITLES.fetch(check.state)
    Item.new(level:, title: "#{instance.name}: #{title}", tenant: instance.tenant, detail: [ check.summary.presence, clock(check.checked_at) ].compact.join(", "),
             href: instance_path(instance, tab: "postgres", anchor: "backups"), action: "Backups")
  end

  # A row of Instances needing attention, without a Services chip's backup reason, which the Backups group lists: the
  # chip shows its other reasons, if any (service_summary), and a row needing attention for backups alone isn't repeated. Its state shows as a chip when at warning or failure.
  def needs_you_instance_item(row)
    signals = row.chips.filter_map { _1.cause ? service_summary(_1.reasons.reject { |reason| reason.cause == :backups }) : _1 }
    state_kind, state_words = row.state
    chips = (state_kind.in?(%i[warn fail]) ? [ [ state_kind, state_words ] ] : []) + signals.map { [ _1.level, "#{_1.label}: #{_1.value}" ] }
    return if chips.empty?

    first = signals.first
    Item.new(level: chips.any? { _1.first == :fail } ? :fail : :warn, title: row.instance.name, tenant: row.instance.tenant, chips:,
             href: first ? instance_signal_path(row.instance, first) : instance_path(row.instance), action: "Open")
  end
end
