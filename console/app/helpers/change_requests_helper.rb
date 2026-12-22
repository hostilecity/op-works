module ChangeRequestsHelper
  STATES = { "waiting_for_approval" => [ :warn, "Waiting for your approval" ], "applying" => [ :warn, "Approved: merging and applying" ], "applied" => [ :ok, "Applied" ],
             "rejected" => [ :fail, "Rejected" ], "failed" => [ :fail, "Failed" ] }.freeze

  # A change's state, as its page and the page of a run started for it say it.
  def change_status(change)
    status(*change_state(change))
  end

  def change_state(change)
    return [ :fail, "Failed at step #{change.move_step_number}" ] if change.resume?
    return [ :warn, "Applying, step #{change.move_step_number} of 5" ] if change.kind == "move" && change.merged? && change.applying?
    if (wait = change.apply_wait)
      return [ :warn, wait == "behind" ? "Approved: waiting for an earlier apply to end" : "Approved: waiting for CI on pull request ##{change.pr_number}" ]
    end

    case change.state
    when "proposing" then [ :warn, change.fleet_state == "registering" ? "Pre-registering the host in fleet-cmdb" : "Opening the pull request and planning it" ]
    when "superseded" then [ :warn, superseded_words(change) ]
    else STATES.fetch(change.state)
    end
  end

  def superseded_words(change)
    return "Superseded by change ##{change.superseded_by_id}" if change.superseded_by_id # CHANGE-PR-CLEANUP

    change.kind == "move" ? "Reverted" : "Superseded by its tenant's deletion"
  end

  # The way back from a run to its change (runs/_header), named for what the owner does there next.
  def change_link_text(change)
    if change.waiting_for_approval? then "Review and approve change ##{change.id} →"
    elsif change.plan_again? then "Plan again on change ##{change.id} →"
    elsif change.resume? then "Resume, revert or abandon on change ##{change.id} →"
    else "Back to change ##{change.id} →"
    end
  end

  # The change's status on its own page (CHANGE-PAGE): a pill, its words beside a dot or a turning ring.
  def change_pill(page)
    kind, words = page.status
    tag.span(words, class: [ "chg-pill", kind.presence ])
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

  # Every run started for the change, oldest first.
  def change_runs(change) = Run.where("parameters->>'change_request' = ?", change.id.to_s).order(:id)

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
