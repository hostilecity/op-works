# A change's steps as its page lists them (CHANGE-STEPS, FR-S.6; mockups change-running.html to change-move.html): those
# its latest apply took, each with its state, its time and the log it is in, then those still to come.
#
# A ChangeStep says only what the worker wrote as it went. What it came to is read with its run: one left running by a
# run that ended stopped with it, and a step that is a run of its own is whatever that run is. So nothing here stays in
# progress, or reads as done, on a worker's silence.
class ChangeSteps
  # name and subject: ChangeStep's. state: :done, :running, :queued (a run of its own that waits for a worker), :waiting
  # (for something outside the console), :failed, :unstarted (a run of its own that couldn't be started), :rejected (the
  # owner stopped it while it waited) or :next.
  # lines: its own in run's log, nil for none to show.
  Step = Data.define(:name, :subject, :label, :failing, :state, :note, :started_at, :finished_at, :run, :lines) do
    # What the page and its address call it: "update_access-shadetree".
    def key = [ name, subject&.parameterize ].compact.join("-")

    def unfinished? = %i[running queued].include?(state)

    # Nobody goes on with it by itself.
    def stopped? = %i[failed unstarted].include?(state)

    def follows? = ChangeStep::FOLLOWS.key?(name)

    def live? = state == :running && run.present?
  end

  # Fleet Security's part, which the change itself records (ChangeRequest#fleet_state) rather than a ChangeStep.
  FLEET = "retire_host".freeze
  FLEET_STATES = { "retired" => :done, "absent" => :done, "by_hand" => :done, "retire_failed" => :failed, "unchecked" => :failed }.freeze
  SHOWN = %w[applying applied failed].freeze

  # Applied changes that may be other than done, for all that columns say: a run that follows one hasn't succeeded, its
  # own apply still goes on, its host or its filesystem waits. Every other applied change is done, so a list needs no
  # steps for it (ChangePage.for). It may name too many, never too few.
  UNDECIDED = <<~SQL.squish.freeze
    change_requests.filesystem_ungrown_at IS NOT NULL OR change_requests.fleet_state IN ('unchecked', 'retire_failed', 'retiring')
    OR EXISTS (SELECT 1 FROM runs WHERE runs.id = change_requests.apply_run_id AND runs.state NOT IN ('succeeded', 'failed', 'cancelled'))
    OR EXISTS (SELECT 1 FROM change_steps LEFT JOIN runs ON runs.id = change_steps.run_id
               WHERE change_steps.change_request_id = change_requests.id AND change_steps.apply_run_id = change_requests.apply_run_id
               AND (change_steps.state = 'failed' OR (change_steps.state = 'follows' AND runs.state IS DISTINCT FROM 'succeeded')))
    OR (change_requests.kind = 'rename' AND change_requests.rename_facts->'left' <> '{}')
    OR (change_requests.kind = 'volume_grow'
        AND EXISTS (SELECT 1 FROM change_steps WHERE change_steps.change_request_id = change_requests.id AND change_steps.apply_run_id = change_requests.apply_run_id)
        AND NOT EXISTS (SELECT 1 FROM change_steps WHERE change_steps.change_request_id = change_requests.id AND change_steps.apply_run_id = change_requests.apply_run_id
                        AND change_steps.name = 'grow_filesystem'))
  SQL

  def self.undecided = ChangeRequest.where(state: "applied").where.not(kind: ChangeRequest::LEGACY_KINDS).where(UNDECIDED)

  # The applied change each of these failed follow-up runs may be of, by run id: the one that recorded it as a step or whose
  # tenant it is for (Run.parts), else, as a retry names no change of its own, the last whose step of that kind the
  # instance had before it. stands says whether it is.
  def self.changes_of(runs)
    found = Run.parts(runs)
    retries = runs.reject { found[_1.id] }
    return found if retries.empty?

    names = ChangeStep::FOLLOWS.select { |_, type| retries.map(&:job_type).include?(type) }.keys
    rows = ChangeStep.where(state: "follows", name: names).joins(:change_request).includes(:change_request)
                     .where(change_requests: { state: "applied", root: retries.map(&:root).uniq }).order(id: :desc).to_a
    known = InstanceNames.new
    retries.each do |run|
      row = rows.find do |step|
        change = step.change_request
        ChangeStep::FOLLOWS[step.name] == run.job_type && step.created_at <= run.created_at && change.root == run.root && known.now(change.root, change.instance_name, since: change.created_at, at: run.created_at) == run.parameters["instance"]
      end
      found[run.id] = row.change_request if row
    end
    found
  end

  # history: shared by the changes of a list (ChangePage.for).
  def initialize(change, history: ChangeHistory.new([ change ]))
    @change = change
    @history = history
    @name = change.instance_name
  end

  # Whether a failed run of a follow-up's work came after this change's step was done, or did other work than its: then it
  # is a failure of its own. Otherwise the step is what it, or a run after it, came to.
  def apart?(run)
    of_step = to_a.find { ChangeStep::FOLLOWS[_1.name] == run.job_type }&.run
    of_step.nil? || of_step.id < run.id
  end

  def to_a = (@to_a ||= build)

  # None for a change from before steps were recorded, and before its first apply.
  def any? = to_a.any?

  def none? = to_a.none?

  def find(key) = to_a.find { _1.key == key }

  # The step to say the change stopped at. Fleet Security's has a card of its own.
  def stopped = to_a.find { _1.stopped? && _1.name != FLEET }

  # Whether the worker still has some of an applied change to do.
  def unfinished? = any? && (applying_still? || to_a.any?(&:unfinished?))

  # The step the worker is on or that is due next, as what is happening: "Growing the disk"; nil for none.
  def doing
    step = to_a.find(&:unfinished?) or return
    step.name == "final_checks" ? step.label : Wording.doing(step.failing.upcase_first)
  end

  def finished_at = to_a.filter_map(&:finished_at).max

  # When the worker finished the apply's own steps, as far as is recorded: its housekeeping comes after it.
  def applied_at = own_rows.filter_map { _1.finished_at || _1.started_at }.max

  # How many lines a run wrote after the last of its steps ended, where step is that one: they are no step's.
  def lines_after(step)
    own = to_a.select { _1.run == step.run && !_1.follows? && _1.lines }
    return 0 if own.empty? || own.any? { _1.lines.end.nil? } || own.max_by { _1.lines.end } != step

    step.run.log_lines.where(position: (step.lines.end + 1)..).count
  end

  # The tenant the instance is in now, where a later move may have taken it.
  def tenant = place.tenants.last

  def moved? = place.tenants.many?

  # The name it has now, where a later rename may have changed it.
  def name_now = place.names.last.first

  # Why nothing is left to do about what this change didn't finish, or nil: what it is about is gone since (:gone, the
  # instance or a tenant change's tenant); a later rebuild made the instance again, volumes and services included
  # (:rebuilt); or it is a rebuild whose instance moved, which can't be tried again (RebuildRequest.retry_change), with its services applied since
  # or none to apply (:moved); or its containers were to be restarted, and its services have no Docker any more (:no_docker).
  def over
    return (:gone unless @history.tenant?(@change.tenant_key)) if @change.kind == "tenant"
    return :gone if place.gone_at
    return (:moved if stopped && moved?) if @change.kind == "rename"
    return unless stopped && (@change.kind == "rebuild" || REMADE.include?(stopped.name))
    return :rebuilt if place.rebuilt_at
    return (:no_docker if no_docker?) if stopped.name == "restart_containers"

    :moved if @change.kind == "rebuild" && moved? && (@change.services_plan_hash.nil? || services_changed_since(rows.fetch([ stopped.name, nil ])))
  end

  # Whether main's services of the instance are known, and Docker isn't one: none at all counts, a file that can't be read
  # doesn't, nor an instance no plan has read yet.
  def no_docker?
    recorded = @history.services([ tenant ], name_now)
    recorded.present? && recorded.problem.blank? && !recorded.services.key?("docker")
  end

  # What a rebuild does over for any change before it: the services, their containers and the root filesystem. A volumes run says for itself.
  REMADE = %w[install_services restart_containers grow_root].freeze

  # Whether its filesystem's growth was left for later, and nothing recorded it since.
  def filesystem_left? = to_a.any? { _1.name == "grow_filesystem" && %i[next waiting].include?(_1.state) }

  # Whether a move waits for the owner to restart its instance, as vSphere wouldn't.
  def restart_by_hand? = to_a.any? { _1.name == "restart_instance" && _1.state == :waiting }

  # Its other attempts, oldest first: [the apply run, its steps].
  def earlier
    records.reject { |id, _| id == @change.apply_run_id && any? }.sort.map { |_, rows| [ rows.first.apply_run, rows.map { own(_1) } ] }
  end

  # The runs of its own the steps name.
  def run_ids = (records.values.flatten.filter_map(&:run_id) + to_a.filter_map { _1.run&.id }).uniq

  private

  def records = (@records ||= (@change.steps.loaded? ? @change.steps : @change.steps.includes(:run, :apply_run)).group_by(&:apply_run_id))

  # The latest of each, where the first was: a rebuild's volumes run, tried again, starts its services' install again.
  def rows = (@rows ||= records.fetch(@change.apply_run_id, []).index_by { [ _1.name, _1.subject ] })

  def own_rows = rows.values.reject(&:follows?)

  def apply_run = @change.apply_run

  # tenants: those the instance has been in since, oldest first. names: [each name it had since, when it took it], the same
  # way. gone_at and rebuilt_at: when it went, and when it was last made again, or nil.
  Place = Data.define(:tenants, :names, :gone_at, :rebuilt_at) do
    def name_at(time) = names.reverse_each.find { |_, from| from.nil? || from <= time }.first
  end

  # Followed through the changes since, a rename to another name included (INSTANCE-RENAME). A request for its name ends the
  # old instance, whatever became of it, and so does another's rename to it.
  def place
    @place ||= begin
      tenants = [ @change.root ]
      names = [ [ @name, nil ] ]
      rebuilt_at = gone_at = nil
      @history.later_changes(@change).each do |later|
        here = later.root == tenants.last
        if later.kind == "rename"
          next unless later.name_changes?
          next names << [ later.instance_name, later.renamed_at ] if here && later.renamed_from == names.last.first
        end
        next unless later.instance_name == names.last.first

        at = later.apply_run&.started_at || later.updated_at
        break gone_at = at if %w[request rename].include?(later.kind) || (later.kind == "retire" && here)

        tenants << later.root if later.kind == "move" && later.source_root == tenants.last
        rebuilt_at = at if later.kind == "rebuild" && here
      end
      Place.new(tenants:, names:, gone_at: gone_at || removed_at(tenants.last, names.last.first), rebuilt_at:)
    end
  end

  # Gone from git and vSphere without the console. One not listed yet, as after a request, isn't.
  def removed_at(tenant, name) = @history.removed_at(tenant, name)&.then { _1 if _1 >= @change.created_at }

  # Applied, and its run still has what follows it to start.
  def applying_still? = @change.applied? && !apply_run.finished?

  def build
    return [] unless SHOWN.include?(@change.state) && apply_run
    left = @change.rename_left? # shown even when its last try ended before its first step
    return [] if (rows.empty? && !apply_run.queued? && !left) || (@change.failed? && checked_since?)

    taken = rows.values.map { own(_1) }
    taken.insert(1, *before_resume) if taken.any?
    taken = renamed(taken) if @change.kind == "rename" && (taken.any? || left)
    taken = with_fleet(taken)
    taken = moving_data(taken) if @change.moves_data?
    taken + ahead(taken)
  end

  # A data move's steps, always in the one order, each with what it says of itself. One that this attempt didn't record,
  # before one that it did, was passed: tried again, a move goes on from a copy it has.
  def moving_data(taken)
    order = plan.map(&:first)
    last = taken.filter_map { order.index(_1.name) }.max or return taken
    passed = (order.first(last) - taken.map(&:name)).map { step(_1, nil, state: :done, note: "Done earlier") }
    page = DataMovePage.new(@change, taken)
    (taken.map { _1.with(note: page.note(_1) || _1.note) } + passed).sort_by { order.index(_1.name) || order.size }
  end

  # Tried again since: what failed is its new check, not this apply.
  def checked_since? = @history.last_check(@change).to_i >= @change.apply_run_id

  def own(row)
    return following(row) if row.follows?

    run = row.run
    ended = row.running? && (run.finished? || carried_out?(row))
    state = ended ? ended_as(row) : row.state.to_sym
    by_hand = row.note == "restart_by_hand" && RESTARTING.include?(@change.move_step)
    state = :waiting if by_hand
    state = rename_left?(row.name) ? :failed : :done if @change.kind == "rename" && carried_out?(row) # whatever its run came to
    step(row.name, row.subject, state:, note: by_hand ? "vSphere wouldn't restart it. Restart it yourself now, if you haven't already." : note(row.note), run:, started_at: row.started_at,
                                finished_at: ended ? run.finished_at : row.finished_at, lines: row.first_line..row.last_line)
  end

  # A move that hasn't seen its instance come back yet.
  RESTARTING = %w[network_applied carded restarted].freeze

  # What a step left running came to. Every one of an applied change's own was done: it is applied only after them.
  def ended_as(row)
    return :done if carried_out?(row) || row.run.succeeded?

    row.run.failure_reason == "rejected" ? :rejected : :failed
  end

  def carried_out?(row) = @change.applied? && row.apply_run_id == @change.apply_run_id

  # A run of its own: its state is the step's. One that failed or was never started may have been tried again since, from
  # wherever that is offered.
  def following(row)
    run = row.run
    run = tried_again(row) || run if run.nil? || (run.finished? && !run.succeeded?)
    return step(row.name, row.subject, state: starting?(row) ? :queued : :unstarted, note: note(row.note)) unless run

    step(row.name, row.subject, state: { "queued" => :queued, "running" => :running, "succeeded" => :done }.fetch(run.state, :failed), run:,
                                started_at: run.started_at, finished_at: run.finished_at, lines: run.started_at ? (1..) : nil)
  end

  # Whether the run that starts it is still at it: the apply, or for a rebuild's services its volumes run.
  def starting?(row)
    return false if row.note

    starter = rows[[ "check_volumes", nil ]]&.run if @change.kind == "rebuild" && row.name == "install_services"
    !(starter || row.apply_run).finished?
  end

  # The later run of the same work for the same target, wherever that is now: one that succeeded, else the last. A
  # rebuild's volumes run must be its own (Runs::ApplyJob#rebuilt). After the instance went, a run is another's.
  def tried_again(row)
    type = ChangeStep::FOLLOWS.fetch(row.name)
    runs = @history.runs(type).select { since?(_1, row) && (row.run_id.nil? || _1.id > row.run_id) }
    runs = case type
    when "service_install", "ssh_keys" then runs.select { of_change?(_1) }
    when "volumes", "services_restart", "system_disk" then runs.select { of_instance?(_1) && (@change.kind != "rebuild" || of_change?(_1)) }
    else runs.select { _1.root == @change.tenant_key && !@history.of_another?(_1, @change) }
    end
    runs.reverse_each.find(&:succeeded?) || (services_changed_since(row) if type == "service_install") || runs.last
  end

  # After the step was due, and before the instance went or a rebuild did the step's work over.
  def since?(record, row)
    ends = place.gone_at || (place.rebuilt_at if REMADE.include?(row.name))
    record.created_at >= row.created_at && (ends.nil? || record.created_at <= ends)
  end

  def of_change?(run) = run.parameters["change_request"].to_s == @change.id.to_s

  def of_instance?(run) = place.tenants.include?(run.root) && run.parameters["instance"] == place.name_at(run.created_at)

  # A services change of the instance applied since: it installed them, as Check and approve does.
  def services_changed_since(row)
    applied = place.names.flat_map { |name, _| @history.services_changes(name) }.uniq.sort_by(&:id)
    applied.reverse_each.find { |change| place.tenants.include?(change.root) && change.instance_name == place.name_at(change.created_at) && change.created_at >= row.created_at && before_gone?(change) }&.apply_run
  end

  def before_gone?(record) = place.gone_at.nil? || record.created_at <= place.gone_at

  # A resumed move goes on where it stopped: what it did before that is done, in the attempt that did it.
  def before_resume
    return [] unless %w[move rail_move].include?(@change.kind) && @change.merged?

    order = plan.map(&:first)
    first = rows.keys.map(&:first).drop(1).filter_map { order.index(_1) }.min || moved_to(order)
    done = records.values.flatten.select(&:done?).index_by(&:name)
    order[1...first].to_a.reject { |name| rows.key?([ name, nil ]) }.map do |name|
      row = done[name]
      row ? own(row) : step(name, nil, state: :done, note: "Done earlier")
    end
  end

  # A move's steps done, by what it records of itself (MoveChange), while this attempt is still at its checks.
  MOVED = { "target_applied" => "release", "forgotten" => "outbound_rules", "network_applied" => "restart_instance", "restarted" => "new_address", "addressed" => "dns_name", "dns" => "move_records", "closed" => "move_card", "carded" => "restart_instance" }.freeze

  def moved_to(order) = order.index(@change.moves_rail? && @change.move_step == "dns" ? "open_rules" : MOVED[@change.move_step]) || 1

  # Whether a step of a rename is left (RenameChange#rename_left).
  def rename_left?(name) = (name == "rename_hostnames" && @change.left_tunnels.any?) || (name == "rename_hostname" && @change.hostname_left?)

  # A rename's steps in its own order, with those that an earlier attempt did, or that what came later settled.
  def renamed(taken)
    order = plan.map(&:first)
    before = records.values.flatten.select(&:done?).index_by(&:name)
    did = if @change.rename_applied? then order.reject { rename_left?(_1) }
    else @change.rename_step ? %w[rename_instance] : []
    end
    missing = did - taken.map(&:name)
    (taken + missing.map { |name| before[name] ? own(before[name]) : step(name, nil, state: :done, note: "Done earlier") }).sort_by { order.index(_1.name) || order.size }
  end

  # Fleet Security's step comes right after what removed the agent.
  def with_fleet(taken)
    return taken unless fleet_kind? && @change.fleet_state

    after = taken.index { %w[delete_instance uninstall_agent].include?(_1.name) } or return taken
    taken.dup.insert(after + 1, fleet_step)
  end

  def fleet_kind? = @change.kind == "retire" || @change.removes_agent?

  def fleet_step
    run = @change.fleet_run
    state = FLEET_STATES[@change.fleet_state] || (run&.queued? ? :queued : :running)
    state = :failed if state == :running && run&.finished?
    step(FLEET, nil, state:, run:, started_at: run&.started_at, finished_at: run&.finished_at, lines: run&.started_at ? (1..) : nil,
                     note: { "absent" => "Fleet Security has no matching host", "by_hand" => "Retire it there yourself" }[@change.fleet_state])
  end

  # What is still to come. Of an applied change only what waits for something: nothing else follows it any more, and a
  # step nobody recorded isn't claimed.
  def ahead(taken)
    left = plan.map { |name, subject| [ name.to_s, subject ] }.reject { |name, subject| taken.any? { _1.name == name && _1.subject == subject } }
    left.reject! { |name, _| name == FLEET && @change.fleet_state }
    left.select! { |name, _| left_of_applied?(name, taken) } if @change.applied? && !applying_still?
    left.map { |name, subject| ahead_step(name, subject) }
  end

  def ahead_step(name, subject)
    return step(name, subject, state: :unstarted) if rename_left?(name) && @change.applied?
    return step(name, subject, state: :next) unless name == "grow_filesystem" && @change.applied?

    run = grown_since
    return step(name, subject, state: :next, note: ("#{@name} is gone" if place.gone_at)) if run.nil? && (place.gone_at || @change.filesystem_ungrown_at.nil?)
    return step(name, subject, state: :waiting, note: "Once #{@name} is running") if run.nil?

    step(name, subject, state: :done, run:, started_at: run.started_at, finished_at: run.finished_at, lines: 1..)
  end

  def left_of_applied?(name, taken)
    case name
    when "grow_filesystem" then @change.filesystem_ungrown_at.present? || grown_since.present? || place.gone_at.present?
    when "rename_hostnames", "rename_hostname" then rename_left?(name)
    when "install_services" then @change.kind == "rebuild" && @change.services_plan_hash.present? && taken.any? { _1.name == "check_volumes" && _1.state != :done }
    end
  end

  # The volumes run that grew the filesystem of a Grow made while its instance was off.
  def grown_since
    return @grown_since if defined?(@grown_since)

    @grown_since = @history.runs("volumes").find { _1.succeeded? && _1.id >= @change.apply_run_id && of_instance?(_1) && before_gone?(_1) }
  end

  # Every step of the change's kind, in the order its job takes them (the spec's table).
  def plan
    @plan ||= [ [ "final_checks" ], *([ "allow_reach" ] if @change.opens_reach? || rows.key?([ "allow_reach", nil ])), *kind_plan.map { Array(_1) } ].map { |name, subject| [ name, subject ] }
  end

  PLANS = {
    "retire" => [ "delete_instance", FLEET ], "volume_add" => %w[attach_volume set_up_volume], "volume_attach" => %w[attach_volume set_up_volume],
    "access" => %w[update_firewall], "access_migrate" => %w[update_firewall], "tenant_root" => %w[delete_tenant], "tidy" => %w[tidy_up], "volume_detach" => %w[unmount_volume detach_volume], "revert" => %w[put_files_back release_hold], "put_back" => %w[put_back], "deploy_key" => %w[save_key put_key], "ssh_key" => %w[save_key]
  }.freeze
  TENANT_PLANS = { "create" => %w[prepare_tenant host_network firewall_network assign_interface], "assign" => %w[tenant_rules], "root" => %w[prepare_tenant], "drop" => %w[remove_tenant_rules unassign_interface],
                   "remove" => %w[delete_firewall_network delete_host_network] }.freeze
  RAIL_MOVE_PLAN = %w[close_rules move_card restart_instance new_address dns_name open_rules].freeze
  MOVE_PLAN = %w[connect release outbound_rules restart_instance new_address dns_name move_records].freeze

  def kind_plan
    case @change.kind
    when "deploy_key" then @change.removes_key? ? %w[drop_key take_key_off] : PLANS.fetch("deploy_key")
    when "ssh_key" then @change.removes_common_key? ? %w[drop_key] : PLANS.fetch("ssh_key")
    when "request" then [ "create_instance", ("install_services" if @change.services_file), ("check_volumes" if Array(@change.files.first.dig("write", "volumes")).any?), ("put_key" if @change.puts_key_on.any?) ].compact
    when "rebuild" then [ "shut_down", "replace_instance", "check_volumes", ("install_services" if services?), ("put_key" if @change.puts_key_on.any?) ].compact
    when "resize" then [ "resize_instance", ("grow_root" if @change.grows_system_disk?) ].compact
    when "volume_grow" then grow_plan
    when "volume_delete" then [ ("unmount_volume" if @change.attached_volume?), "delete_disk" ].compact
    when "services" then services_plan
    when "access_control" then @change.roots.map { [ "update_access", _1 ] }
    when "access_list" then [ *@change.roots.map { [ "update_access", _1 ] }, "save_list" ]
    when "put_back" then @change.puts_back_several? ? @change.put_back_roots.map { [ "put_back", _1 ] } : PLANS.fetch("put_back")
    when "tenant" then [ *("prepare_tenant" if @change.tenant_rail && @change.tenant_step == "remove"), *TENANT_PLANS.fetch(@change.tenant_step) ]
    when "move" then [ *MOVE_PLAN, ("restart_containers" if services&.services.to_h.key?("docker")) ].compact
    when "rename" then rename_plan
    when "rail_move" then [ *RAIL_MOVE_PLAN, ("restart_containers" if services&.services.to_h.key?("docker")) ].compact
    else PLANS.fetch(@change.kind, [])
    end
  end

  # Only the steps it has something to do in (Runs::RenameWork).
  def rename_plan
    [ "rename_instance", ("rename_rules" if @change.renames_rules?), ("rename_hostnames" if (@change.dns_changes? && @change.rename_tunnels.any?) || @change.left_tunnels.any?), ("rename_hostname" if @change.name_changes? || @change.hostname_left?) ].compact
  end

  # An instance that is off isn't shut down or started, and one grown by an earlier run isn't either.
  def grow_plan
    return %w[grow_disk] unless @change.attached_volume?

    shut = rows[[ "shut_down", nil ]]
    restarts = shut ? shut.note != "was_off" : @change.needs_power_off && !rows.key?([ "grow_disk", nil ])
    [ ("shut_down" if restarts), "grow_disk", ("start_instance" if restarts), "grow_filesystem" ].compact
  end

  # A move of data has steps of its own (MOUNT-MOVE). A record taken over moves last, once the tunnel serves its hostname (TUNNEL-ROUTE-TAKEOVER).
  def services_plan
    return data_move.cancel? ? %w[update_services] : %w[copy_data stop_service copy_changes start_moved] if @change.moves_data?
    return [ *("update_access" if @change.signs_in?), "update_services", "check_tunnel", ("update_tunnel" unless @change.tunnel_settled?) ].compact if @change.takes_over.any?

    [ *("update_access" if @change.signs_in?), *([ "uninstall_agent", FLEET ] if @change.removes_agent?), ("stop_tunnel" if @change.removes_tunnel?), ("remove_runner" if @change.removes_runner?),
      ((@change.removes_tunnel? ? "delete_tunnel" : "update_tunnel") if @change.tunnel? && !@change.tunnel_settled?), "update_services" ].compact
  end

  # The instance's services as main has them: in the source until a move's records have moved.
  def services = @history.services([ @change.root, @change.source_root ].compact, @name)

  # Whether a rebuild installs services: known once applied (Runs::ApplyJob#request_services_plan), else by main's.
  def services? = @change.applied? ? @change.services_plan_hash.present? : services.present?

  def step(name, subject, state:, note: nil, run: nil, started_at: nil, finished_at: nil, lines: nil)
    label, failing = words(name, subject)
    Step.new(name:, subject:, label:, failing: failing || label.downcase_first, state:, note:, started_at:, finished_at:, run:, lines:)
  end

  def note(name)
    { "was_off" => "#{@name} was off already", "grown_already" => "It was grown already", "gone_already" => "It was deleted already", "there_already" => "It was on the new network already", "no_rules" => "No outbound rules to move",
      "restart_by_hand" => "vSphere wouldn't restart it", "another_going" => "Another run was already going" }[name]
  end

  # What moves and where to, in words.
  def data_move = (@data_move ||= DataMovePage.new(@change, []))

  # [the step's name on the page, and after "Couldn't" where that needs more than it].
  def words(name, subject)
    return [ @change.closes_reach? ? "Close its port" : "Open its port", "#{@change.closes_reach? ? 'close' : 'open'} its port" ] if name == "allow_reach" && @change.reach_rules == @change.use_openings

    return [ "Put #{Tenants::Roots.label(subject)} back" ] if name == "put_back" && subject

    fixed = WORDS[name] and return fixed

    case name
    when "copy_data" then [ "Copy the data", "copy #{data_move.data}" ]
    when "stop_service" then [ "Stop #{data_move.service}" ]
    when "start_moved" then [ "Start #{data_move.service} from #{data_move.to}" ]
    when "create_instance" then [ "Create #{@name}" ]
    when "resize_instance" then @change.grows_system_disk? ? [ "Grow the system disk", "grow #{@name}'s system disk" ] : [ "Resize #{@name}" ]
    when "delete_instance" then [ "Delete #{@name}" ]
    when "attach_volume" then [ "Attach #{volume}" ]
    when "set_up_volume" then [ "Set it up", "set up #{volume}" ]
    when "unmount_volume" then [ "Unmount #{volume}" ]
    when "detach_volume" then [ "Detach #{volume}" ]
    when "shut_down" then [ "Shut down #{@name}" ]
    when "start_instance" then [ "Start #{@name}" ]
    when "restart_instance" then [ "Restart #{@name}" ]
    when "replace_instance" then [ "Replace #{@name}" ]
    when "check_volumes" then [ "Check its volumes", "check #{@name}'s volumes" ]
    when "install_services" then [ "Install its services", "install #{@name}'s services" ]
    when "update_services" then [ "Update #{@name}'s services" ]
    when "restart_containers" then [ "Restart its containers", "restart #{@name}'s containers" ]
    when "new_address" then [ "Get its new address", "get #{@name}'s new address" ]
    when "dns_name" then [ "Update its DNS name", "update #{@name}'s DNS name" ]
    when "outbound_rules" then [ "Move its outbound rules", "move #{@name}'s outbound rules" ]
    when "move_records" then [ "Move its services, backups and history", "move #{@name}'s services, backups and history" ]
    when "connect" then [ "Connect #{@name} to #{@change.target_label}'s network" ]
    when "close_rules" then [ "Close what no longer holds", "close what no longer holds for #{@name}" ]
    when "move_card" then [ "Move it to the #{@change.rail_to} rail", "move #{@name} to the #{@change.rail_to} rail" ]
    when "open_rules" then [ "Open what is new", "open what is new for #{@name}" ]
    when "release" then [ "Release it from #{@change.source_label}", "release #{@name} from #{@change.source_label}" ]
    when "rename_instance", "rename_hostnames" then rename_words(name)
    when "rename_hostname" then [ "Change its hostname", "change #{@name}'s hostname" ]
    when "put_files_back" then [ "Put its files back", "put #{@name}'s files back" ]
    when "update_access" then @change.signs_in? ? [ "Set up its sign-in", "set up #{@change.online['hostname']}'s sign-in" ] : [ @change.roots.size > 1 ? "Update Cloudflare Access for #{Tenants::Roots.label(subject)}" : "Update Cloudflare Access", "update Cloudflare Access" ]
    else tenant_words(name)
    end
  end

  def rename_words(step)
    if step == "rename_hostnames"
      hosts = @change.rename_hostnames
      return [ "Point #{hosts.one? ? hosts.first : 'its hostnames'} at its new name", "point #{hosts.one? ? hosts.first : "#{@name}'s hostnames"} at its new name" ]
    end

    what = [ ("name" if @change.name_changes?), ("DNS name" if @change.dns_changes?) ].compact.to_sentence
    [ "Change its #{what}", "change #{@change.renamed_from}'s #{what}" ]
  end

  WORDS = {
    "copy_changes" => [ "Copy the last changes" ],
    "rename_rules" => [ "Update access rules" ],
    "allow_reach" => [ "Allow what it must reach", "allow what it must reach" ],
    "final_checks" => [ "Final checks", "finish the final checks" ], "grow_disk" => [ "Grow the disk" ], "grow_filesystem" => [ "Grow the filesystem" ], "grow_root" => [ "Grow the filesystem" ], "delete_disk" => [ "Delete the disk" ],
    "uninstall_agent" => [ "Uninstall the agent" ], "stop_tunnel" => [ "Stop the tunnel" ], "remove_runner" => [ "Remove the runner" ], "check_tunnel" => [ "Check that the tunnel is connected" ],
    "update_tunnel" => [ "Update the tunnel in Cloudflare" ],
    "delete_tunnel" => [ "Delete it in Cloudflare", "delete the tunnel in Cloudflare" ], "update_firewall" => [ "Update the firewall" ], "save_list" => [ "Save the list" ],
    FLEET => [ "Retire its host in Fleet Security" ], "delete_tenant" => [ "Delete the tenant" ], "tidy_up" => [ "Finish tidying up" ], "release_hold" => [ "Release the hold" ], "put_back" => [ "Put it back" ], "save_key" => [ "Save the key" ], "drop_key" => [ "Take the key off the list" ], "take_key_off" => [ "Take the deploy key off", "take the deploy key off the instance" ], "put_key" => [ "Add the deploy key", "add the deploy key to every instance" ]
  }.freeze

  def tenant_words(name)
    tenant = Tenants::Roots.label(@change.tenant_key)
    { "prepare_tenant" => [ "Prepare #{tenant}" ], "host_network" => [ "Create its network on the host", "create #{tenant}'s network on the host" ],
      "firewall_network" => [ "Create it on the firewall", "create #{tenant}'s network on the firewall" ], "assign_interface" => [ "Assign its interface", "assign #{tenant}'s interface" ],
      "tenant_rules" => [ "Set up its addresses and rules", "set up #{tenant}'s addresses and rules" ], "remove_tenant_rules" => [ "Remove its rules and addresses", "remove #{tenant}'s rules and addresses" ],
      "unassign_interface" => [ "Unassign its interface", "unassign #{tenant}'s interface" ], "delete_firewall_network" => [ "Delete its network on the firewall", "delete #{tenant}'s network on the firewall" ],
      "delete_host_network" => [ "Delete it on the host", "delete #{tenant}'s network on the host" ] }.fetch(name)
  end

  # "volume data", from what the change says of it.
  def volume
    return @change.volume_name if @change.detach?
    return "volume #{File.basename(@change.volume_path, '.vmdk')}" if @change.volume_path

    @volume ||= ChangeTitle.new(@change).now[/(?<!a )\bvolume \S+/] || "the volume"
  end
end
