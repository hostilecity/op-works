# The top bar's bell (TOPBAR-BELL, FR-1.4, FR-S.6; mockups topbar-bell.html, topbar-bell-empty.html): what waits on the
# owner now, read on each page load from what the console already records. Nothing is stored or marked read: an item goes
# once what caused it is dealt with. Every tenant's items, each saying its tenant (a legacy one with its Legacy tag). One query for each source, however
# many items; no worker calls, no Terraform, nothing read from GitHub or fleet-cmdb.
module NeedsYouHelper
  # An approval whose fleet-cmdb token window ends within this long is listed under its deadline.
  DEADLINE_WITHIN = 4.hours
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
      now = Time.current
      due, waiting = ChangeRequest.waiting.includes(:plan_run).order(:id).partition { needs_you_due?(_1, now) }
      groups = [
        Group.new(key: "due", title: "Approve before the deadline", items: due.sort_by { _1.approve_by || now - 1.year }.map { needs_you_due_item(_1, now) }),
        Group.new(key: "wait", title: "Waiting for your approval", items: waiting.sort_by { [ needs_you_plan_ready_at(_1), _1.id ] }.map { needs_you_waiting_item(_1) }),
        Group.new(key: "tenant", title: "Tenant waiting for you", items: needs_you_tenants),
        Group.new(key: "apply", title: "Apply failed: plan again", items: needs_you_failed_applies),
        Group.new(key: "runs", title: "Failed runs", items: needs_you_failed_runs),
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
    Tenant.networked.where(state: "awaiting_assignment").order(:key).map do |tenant|
      Item.new(level: :warn, title: "Tenant #{tenant.name}: assign #{tenant.interface_name} by hand", tenant: tenant.key,
               detail: "OPNsense refused the assignment", href: tenant_path(tenant.name, anchor: "assign"), action: "Assign")
    end
  end

  # Waiting with a token that's expired, or whose approval window closes within DEADLINE_WITHIN.
  def needs_you_due?(change, now) = change.token_expired?(now:) || (change.approve_by.present? && change.approve_by <= now + DEADLINE_WITHIN)

  def needs_you_due_item(change, now)
    expired = change.token_expired?(now:) || change.approve_by < now
    detail = if expired
      "Token expired: request a new one"
    else
      safe_join([ tag.span("approve by #{clock(change.approve_by)}, in #{distance_of_time_in_words(now, change.approve_by)},", class: "bell-due"),
                  " after which the token must be requested again" ])
    end
    Item.new(level: expired ? :fail : :warn, title: change.audit_label, tenant: change.root, detail:,
             href: change_request_path(change), action: "Review")
  end

  # When the change's plan was ready: its plan run's end, or, without one, when the change last changed. The waiting
  # group is ordered by it, oldest first.
  def needs_you_plan_ready_at(change) = change.plan_run&.finished_at || change.updated_at

  def needs_you_waiting_item(change)
    Item.new(level: :wait, title: change.audit_label, tenant: change.root, detail: "plan ready since #{clock(needs_you_plan_ready_at(change))}",
             href: change_request_path(change), action: "Review")
  end

  # Failed changes Plan again can take up (ChangeRequest.plan_again): merged, or approved with a pull request and then
  # stopped around the merge. Plan again, on the change's page, plans main and asks again; a merged move is resumed
  # there instead (TENANT-MOVE).
  def needs_you_failed_applies
    ChangeRequest.plan_again.includes(:apply_run).order(:id).map do |change|
      failed_at = change.apply_run&.finished_at || change.updated_at
      Item.new(level: :fail, title: change.audit_label, tenant: change.root, detail: "#{change.replan? ? 'plan refused' : 'apply failed'} #{clock(failed_at)}: #{change.failure.to_s.truncate(160)}",
               href: change_request_path(change), action: change.kind == "move" && change.merged? ? "Resume" : "Plan again")
    end
  end

  # A later run of the same job type supersedes a failed one, whatever its outcome: with the same parameters, or, for a
  # restore, of the same instance (its database, target and time are the owner's choice each time).
  SUPERSEDED = <<~SQL.squish.freeze
    EXISTS (SELECT 1 FROM runs later WHERE later.job_type = runs.job_type AND later.id > runs.id
            AND (later.parameters = runs.parameters
                 OR (runs.job_type = 'restore' AND later.root = runs.root AND later.parameters->>'instance' = runs.parameters->>'instance')))
  SQL
  # A run naming an instance that's gone from main, or a root no longer the console's, has nothing left to act on.
  GONE = <<~SQL.squish.freeze
    (runs.parameters ? 'instance' AND NOT EXISTS (SELECT 1 FROM instances WHERE instances.removed_at IS NULL
                                                  AND instances.tenant = runs.root AND instances.name = runs.parameters->>'instance'))
  SQL

  # Failed runs not yet superseded, newest first. A run naming a change is left out: a pending change has its own item
  # (approval, or Apply failed), and an ended one has nothing left to act on.
  def needs_you_failed_runs
    Run.where(state: "failed").where.not(job_type: QUIET_JOB_TYPES).where.not("runs.parameters ? 'change_request'")
       .where.not(SUPERSEDED).where.not(GONE).where("runs.root IS NULL OR runs.root IN (?)", [ *Tenants::Roots.tenants, *Tenants::Roots::SYSTEM ])
       .order(id: :desc).map do |run|
      Item.new(level: :fail, title: "#{run.job_type.humanize} ##{run.id}", tenant: run.root,
               detail: "#{run.failure_text.downcase_first}, #{clock(run.finished_at || run.updated_at)}; not run again since", href: run_path(run), action: "Log")
    end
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
             href: first ? instance_path(row.instance, tab: first.tab, anchor: first.anchor) : instance_path(row.instance), action: "Open")
  end
end
