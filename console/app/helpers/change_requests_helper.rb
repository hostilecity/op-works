module ChangeRequestsHelper
  # The change's status on its own page (CHANGE-PAGE): a pill, its words beside a dot or a turning ring.
  def change_pill(page)
    kind, words = page.status
    tag.span(words, class: [ "chg-pill", kind.presence ])
  end

  # What a change is about, for its links: [ its name, its page where the change shows ], or nil once it is gone, and for one
  # that is about nothing with a page of its own.
  def change_about(page)
    change = page.change
    return if change.legacy?

    if change.exposure
      instance = Instance.current.find_by(id: change.exposure["instance"])
      return [ instance.name, instance_path(instance) ] if instance
    end
    if (instance = change.online_instance) then return [ instance.name, instance_path(instance) ] end
    if change.kind != "tenant" && (instance = Instance.current.find_by(name: page.steps.name_now))
      kind = ChangeList.type_of(change)
      return [ instance.name, instance_path(instance, tab: (kind if kind.in?(%w[disks services]))) ]
    end
    tenant = Tenant.current.find_by(key: page.tenant) if change.kind.in?(%w[tenant access])
    [ tenant.name, tenant_page_path(tenant, tab: ("access" if change.kind == "access")) ] if tenant
  end

  # Where a change is, in a list: its tenant, or both of a move's.
  def change_place(page)
    change = page.change
    return "#{change.source_label} → #{change.target_label}" if change.kind == "move"

    return pluralize(change.put_back_kept.size, "tenant") if page.tenant.nil? && change.puts_back_several?

    page.tenant && Tenants::Roots.label(page.tenant)
  end

  EFFECT_MARKS = { "warn" => :warn, "bad" => :fail }.freeze

  # An effect's icon: a warning, a loss, or a plain tick.
  def effect_mark(level)
    return tag.svg(status_mark(EFFECT_MARKS.fetch(level)), width: 18, height: 18, viewBox: "0 0 24 24", "aria-hidden": "true") if EFFECT_MARKS.key?(level)

    tag.svg(tag.circle(cx: 12, cy: 12, r: 9.5, fill: "none", stroke: "#5b6470", "stroke-width": "1.8") +
            tag.path(d: "M7.5 12.5l3 3 6-6.5", fill: "none", stroke: "#5b6470", "stroke-width": "2", "stroke-linecap": "round", "stroke-linejoin": "round"),
            width: 18, height: 18, viewBox: "0 0 24 24", "aria-hidden": "true")
  end

  # The last line of a summary, or nil when it can't be said: something else changes, or a services check can't prove it.
  def change_bounds(change, facts)
    if facts["nothing"]
      return "Nothing changes. #{change.instance_name} can't be resized or retired until this is done." if change.kind == "tidy"
      return "Nothing changes: #{change.instance_name} stays in #{change.source_label}" if change.kind == "revert"

      # Its rows, its own effect or its list's addresses say what a change with an empty plan is for.
      return change.access_list || %w[access_migrate tenant tenant_root].include?(change.kind) ? "Nothing else changes" : "Nothing changes"
    end
    "Nothing else changes" if facts["complete"]
  end

  # One of a summary's undescribed settings: "memory 4096 → 8192", or its name and why its value isn't here.
  def also_setting(setting)
    return "#{setting['name']}: #{setting['note']}" if setting["note"]

    setting.key?("was") ? "#{setting['name']} #{setting['was']} → #{setting['value']}" : "#{setting['name']} #{setting['value']}"
  end

  # Terraform's own words for the plan, from its run's log: from the first resource to the last count and the outputs it
  # changes. Empty for a run that has none (a services check), or whose log doesn't read so.
  PLAN_FIRST = /\A\s*# \S.* (?:will|must) be |\ATerraform will perform |\AChanges to Outputs:/
  PLAN_LAST = /\A(?:Plan: \d|No changes\.|Changes to Outputs:)/

  # cut: its start is further back than the newest lines read here.
  PlanText = Data.define(:lines, :cut)

  def plan_text(run)
    printed = run.log_lines.where(stream: "out")
    read = printed.reorder(position: :desc).limit(RunsController::LOG_TAIL).pluck(:position, :text).reverse
    lines = read.map(&:last)
    cut = read.size == RunsController::LOG_TAIL && printed.where(position: ...read.first.first).where("text ~ ?", "^Terraform will perform |^\\s*# \\S.* (will|must) be |^Changes to Outputs:").exists?
    first = cut ? 0 : lines.index { _1.match?(PLAN_FIRST) }
    last = lines.rindex { _1.match?(PLAN_LAST) }
    last += lines.drop(last + 1).take_while { _1.match?(/\A\s+\S/) }.size if last && lines[last].start_with?("Changes to Outputs:")
    PlanText.new(lines: first && last && last > first ? lines[first..last] : [], cut:)
  end

  PLAN_SIGNS = { "-" => "del", "+" => "add", "~" => "mod" }.freeze

  def plan_line(text) = tag.span("#{text}\n", class: PLAN_SIGNS[text[/\A\s*(-\/\+|\+\/-|[-+~]) /, 1].to_s.first])

  # Every run started for the change, those its steps name included, oldest first; and the housekeeping its apply and its
  # services' install started, which name no change: the refresh plans, and the check after an install. The refresh plans
  # are the first of each root after the apply's own steps: one before that, as the hourly plans can be, isn't its.
  def change_runs(change, steps)
    runs = Run.where("parameters->>'change_request' = ?", change.id.to_s).or(Run.where(id: steps.run_ids))
    return runs.order(:id) if steps.none?

    system = Run.where(started_by_type: "system")
    during = ->(run) { run.started_at..(run.finished_at || Time.current) }
    if change.applied? && change.kind != "tenant" && (from = steps.applied_at)
      refreshes = system.where(job_type: "plan", root: change.roots, created_at: from..(change.apply_run.finished_at || Time.current))
      runs = runs.or(Run.where(id: refreshes.group(:root).minimum(:id).values))
    end
    install = steps.to_a.find { _1.name == "install_services" }&.run
    runs = runs.or(system.where(job_type: "service_check", root: change.root, created_at: during.(install)).where("parameters->>'instance' = ?", change.instance_name)) if install&.started_at
    runs.order(:id)
  end

  STEP_CLASSES = { done: "done", running: "run", failed: "fail", unstarted: "fail" }.freeze
  STEP_WORDS = { done: "Done", running: "In progress", queued: "Waiting", waiting: "Waiting", failed: "Failed", unstarted: "Not started", rejected: "Stopped", next: "Not started" }.freeze

  def step_class(step) = STEP_CLASSES.fetch(step.state, "wait")

  def step_words(step) = STEP_WORDS.fetch(step.state)

  STEP_MARKS = { "done" => [ "M5 13l5 5 9-11", 4 ], "fail" => [ "M12 4v10M12 20v.2", 4 ] }.freeze

  # A tick, an exclamation mark, or nothing in the ring.
  def step_mark(step)
    path, width = STEP_MARKS[step_class(step)]
    tag.span((tag.svg(tag.path(d: path), width: 12, height: 12, viewBox: "0 0 24 24", fill: "none", stroke: "#fff", "stroke-width": width, "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true") if path), class: "ic")
  end

  # How long a step took, or has taken so far, which the page counts on by itself (elapsed_controller).
  def step_time(step)
    return tag.span(class: "tm") unless step.started_at && (step.finished_at || step.state == :running)

    seconds = [ ((step.finished_at || Time.current) - step.started_at).round, 0 ].max
    counting = { controller: "elapsed", elapsed_seconds_value: seconds } if step.state == :running
    tag.span(duration_words(seconds), class: "tm", data: counting)
  end

  # What changed last, for a screen reader: the lines of a log aren't read out, a step's state is.
  def step_announcement(steps)
    step = steps.to_a.reverse_each.find { %i[running failed unstarted].include?(_1.state) } || steps.to_a.reverse_each.find { _1.state == :done }
    "#{step.label}: #{step_words(step).downcase}" if step
  end

  # A change's pull request on GitHub (P2-APPROVE-APPLY): built from the configured repository and the number, never from
  # a URL an API answered with. The repository is validated as owner/name when the integration is saved.
  def pull_request_url(change)
    repository = Integrations::GithubApp.repository
    return nil unless change.pr_number && repository.match?(%r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z})

    "https://github.com/#{repository}/pull/#{change.pr_number.to_i}"
  end

  # A move's step on its page (TENANT-MOVE; mockup instance-move-run.html): done, failed, running or waiting. current:
  # the step it takes next (6 once it's done).
  def move_step_state(change, number, current)
    return :done if number < current
    return :waiting unless number == current

    { "failed" => :failed, "applying" => :running }.fetch(change.state, :waiting)
  end

  MOVE_SUBSTEPS = %w[restarted addressed dns].freeze

  # Step 4's three parts each show done once the step recorded reaches it; every line of a step done is done.
  def move_substep_done?(change, number, index, state)
    return true if state == :done
    return false unless number == 4

    reached = MOVE_SUBSTEPS.index(change.move_step.to_s)
    !reached.nil? && index <= reached
  end
end
