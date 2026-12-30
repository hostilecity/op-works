# What a change's page says (CHANGE-PAGE, FR-S.2, FR-S.6; mockups change-*.html): one headline, one status, and when
# something needs saying, one sentence with the reason under it. The spec's table of states is this class; the change's
# own states and what each allows stay ChangeRequest's.
class ChangePage
  # tone: "bad", "warn" or "info". now: the sentence. why: the failure's own words, whole. cause: why the run failed, when those
  # say only how its tool ended (FAILURE-WHY; Runs::Why). It leads, unless the state something was left in matters more.
  Notice = Data.define(:tone, :now, :why, :cause, :leads) do
    def initialize(tone:, now:, why:, cause: nil, leads: true) = super
  end

  # How long the worker starts an instance it shut down again by itself (Runs::VolumeSize).
  RESTORES = Runs::VolumeSize::POWER_RESTORE_WITHIN

  attr_reader :change, :title, :steps

  # done: an applied change known to be done (ChangeSteps.undecided), so its steps aren't read for its status.
  def initialize(change, done: false, history: ChangeHistory.new([ change ]))
    @change = change
    @done = done
    @title = ChangeTitle.new(change)
    @name = change.instance_name
    @history = history
    @steps = ChangeSteps.new(change, history:)
  end

  # A status by what it asks of the owner, for a list's filter.
  GROUPS = { "needs_you" => "Needs you", "in_progress" => "In progress", "needs_attention" => "Needs attention", "done" => "Done", "not_done" => "Not done" }.freeze
  # Every kind a status has, and its group. "" waits for the owner's approval; "held" is applied and goes on by itself once its
  # instance is on, which nobody approves. What shows a status has each kind on purpose (spec/helpers/change_status_spec.rb).
  GROUP_OF = { "" => "needs_you", "run" => "in_progress", "held" => "in_progress", "bad" => "needs_attention", "ok" => "done", "off" => "not_done" }.freeze

  # The pages of a list's changes, for their titles and statuses, in the same few queries however many: the steps are read
  # of only those whose status they decide or name, and what came after is read once for them all (ChangeHistory).
  def self.for(changes)
    undecided = ChangeSteps.undecided.where(id: changes.map(&:id)).ids.to_set
    done = changes.select { _1.applied? && !_1.legacy? && undecided.exclude?(_1.id) }.to_set
    ActiveRecord::Associations::Preloader.new(records: changes, associations: :apply_run).call
    ActiveRecord::Associations::Preloader.new(records: changes.reject { done.include?(_1) }, associations: [ :fleet_run, { steps: %i[run apply_run] } ]).call
    history = ChangeHistory.new(changes.reject { done.include?(_1) })
    changes.map { new(_1, done: done.include?(_1), history:) }
  end

  # Every change that needs attention, oldest first: Activity's filter, and what the bell lists (owner, 2026-12-22). One that
  # failed before anything was done too, until it is made again or dismissed (owner, 2026-12-27).
  def self.needing_attention
    ids = [ ChangeRequest.plan_again, ChangeRequest.unanswered, ChangeSteps.undecided ].map { |found| ChangeRequest.where(id: found.select(:id)) }.reduce(:or)
    self.for(ids.order(:id).to_a).select { _1.group == "needs_attention" }
  end

  # What went wrong, for a change that needs attention: the page's headline, or its part in Fleet Security.
  def trouble = change.applied? && stopped.nil? ? "Its host may not be retired in Fleet Security" : headline

  # When it did.
  def troubled_at = (stopped&.run || (stopped ? change.apply_run : change.fleet_run) || change.apply_run)&.finished_at || change.updated_at

  # The changes whose steps have a say, or whether they can still be made again, each by its page: { group => ids }. Read once
  # for a list and its counts; in needing_attention's order, so that a page with both asks once.
  def self.undecided = self.for((ChangeSteps.undecided.to_a + ChangeRequest.unanswered.to_a).sort_by(&:id)).group_by(&:group).transform_values { |pages| pages.map { _1.change.id } }

  # The changes of a group: by their columns, but the undecided ones each by its page.
  def self.in_group(group, undecided: self.undecided)
    ids = undecided.fetch(group, [])
    current = ChangeRequest.where.not(kind: ChangeRequest::LEGACY_KINDS)
    settled = case group
    when "needs_you" then current.where(state: "waiting_for_approval")
    when "in_progress" then current.where(state: %w[proposing applying])
    when "needs_attention" then ChangeRequest.plan_again
    when "done" then current.where(state: "applied").where.not(id: ChangeSteps.undecided.select(:id))
    else ChangeRequest.where(kind: ChangeRequest::LEGACY_KINDS).or(ChangeRequest.where(state: %w[rejected superseded]))
                      .or(ChangeRequest.where(state: "failed").where.not(id: ChangeRequest.plan_again.select(:id)).where.not(id: ChangeRequest.unanswered.select(:id)))
    end
    ChangeRequest.where(id: settled.select(:id)).or(ChangeRequest.where(id: ids))
  end

  def group = GROUP_OF.fetch(status.first)

  # Whether it only waits for its instance to be on.
  def held? = status.first == "held"

  # The status as a list says it: the step it is on, or what went wrong in the page's own headline, where there is one.
  def brief
    kind, words = status
    case kind
    when "run" then [ kind, steps.doing || words ]
    when "bad" then [ kind, retitled? ? headline : words ]
    else [ kind, words ]
    end
  end

  # The summary of the plan this change has, or nil. Not while another is being made, and not of a change that stopped:
  # what its plan would have done isn't what happened.
  def summary = (change.plan_facts if change.waiting_for_approval? || change.applying? || change.applied?)

  # Closed, unless something is deleted or replaced, or there is no summary to go by.
  def details_open?
    facts = change.plan_facts
    return change.waiting_for_approval? if facts.nil?

    facts["destroys"] == true && !change.proposing?
  end

  # Whether the page may refresh itself: never while a code may be being typed on it (review R88-4).
  def live? = change.rejecting? || (!change.waiting_for_approval? && !resumable?)

  def resumable? = change.resumable? && !change.abandoning?

  # [the pill's class, its words].
  def status
    return [ "off", "History" ] if change.legacy?
    return [ "run", "Final checks" ] if change.apply_wait
    return [ "run", "Rejecting" ] if change.rejecting?

    case change.state
    when "proposing" then [ "run", "Checking" ]
    when "waiting_for_approval" then [ "", "Needs you" ]
    when "applying" then [ "run", "In progress" ]
    when "applied" then applied_status
    when "rejected" then [ "off", "Rejected" ]
    when "superseded" then [ "off", undone? ? "Undone" : "Replaced" ]
    else attention? || unanswered? ? [ "bad", "Needs attention" ] : [ "off", "Not done" ]
    end
  end

  # A failure something can still be done about here: Try again, or a move's Resume.
  def attention? = change.failed? && (change.plan_again? || change.resume?)

  # A failure with nothing to try again, that nobody has dealt with: not made again as another change, nor dismissed. Not once
  # there is nothing left to make it on.
  def unanswered?
    return @unanswered if defined?(@unanswered)

    @unanswered = change.unanswered? && !needless? && !remade? && !instance_left?
  end

  # Whether it may be put aside: one that is half done, or whose instance may be off, stays until it is made again.
  def dismissable? = unanswered? && change.left_nothing?

  # A host in Fleet Security the console can try again to retire. One it never had, or that is the operator's to retire, is
  # done with a note (owner, 2026-12-21).
  FLEET_ATTENTION = %w[unchecked retire_failed].freeze

  def fleet_attention? = change.applied? && (FLEET_ATTENTION.include?(change.fleet_state) || change.fleet_lost?)

  # A Grow whose instance was off. The plans forget it once the instance is gone, which doesn't mean that it grew.
  def ungrown? = change.applied? && (change.filesystem_ungrown_at.present? || (change.kind == "volume_grow" && steps.filesystem_left? && steps.over.present?))

  # Applied, and the runs that follow it (CHANGE-STEPS): still going, so it isn't done yet (owner, 2026-12-21), or the
  # step that stopped. The change's own state is applied all along.
  def following? = change.applied? && stopped.nil? && steps.unfinished?

  def stopped = (steps.stopped if change.applied?)

  # It didn't finish, and nothing is left to do about it: why (ChangeSteps#over), or nil.
  def past
    return @past if defined?(@past)

    @past = (steps.over if stopped || (ungrown? && !following?))
  end

  def past? = past.present?

  # A Detach's own words for where it stands.
  def detach = (@detach ||= DetachPage.new(change) if change.detach?)

  # A move of a service's data, the same.
  def data_move = (@data_move ||= DataMovePage.new(change, steps.to_a) if change.moves_data?)

  # Its first copy failed, before anything was merged.
  def copy_stopped? = !change.merged? && data_move.present? && steps.stopped&.name == "copy_data"

  # The instance whose stopped move can be ended beside Try again, with the data on the disk it was on: cancelled while it is
  # still there, as far as is known, or moved back once it isn't.
  def move_back_on = (Instance.current.find_by(tenant: change.root, name: change.instance_name) if change.move_to_take_back? && !data_move.cancel?)

  def move_back_words = data_move.there? ? "Move back" : "Cancel the move"

  # The instance whose disk still has the old copy that this move kept, or nil once that is gone.
  def old_copy_on
    return unless change.moves_data? && change.data_move["kept"]

    instance = Instance.current.find_by(tenant: change.root, name: InstanceNames.new.now(change.root, change.instance_name, since: change.created_at))
    instance if instance && ChangeRequest.kept_copies(instance).include?(change)
  end

  def headline
    return title.now if change.legacy?
    return failed_headline if change.failed?
    return "Couldn't #{stopped.failing}" if stopped
    return title.doing if following?
    return past? ? "Volume #{volume} grew, its filesystem may not have" : "Volume #{volume} grew, its filesystem didn't yet" if ungrown?

    case change.state
    when "applying" then title.doing
    when "applied" then title.done
    else title.now
    end
  end

  # Whether the headline is something else than the change's title, which then goes under it.
  def retitled? = ![ title.now, title.doing, title.done ].include?(headline)

  # What to say before anything else on the page, or nil.
  def notice
    said = said_notice or return
    return said unless cause && !put_back_first && !past?

    # What the console said is whole in one of the two, without how the tool ended.
    now = Runs::Why.wordless?(said.now) ? cause.rest(said.now) : said.now
    said.with(cause:, now: now.to_s, why: cause.rest(said.why), leads: power_off_at.nil? && !instance_gone? && !change.resume?)
  end

  # Why the run that stopped the change failed, or nil when the change has its own words for it, or an older run's.
  def cause
    return @cause if defined?(@cause)

    why = (stopped ? stopped.run : (@history.last_run(change) if change.failure.present?))&.why
    @cause = (why if why && (stopped || change.failure.downcase.include?(why.message.downcase)))
  end

  # Why it stopped, in one sentence, for a list.
  def because = cause&.sentence || change.failure

  # Why Approve can't go ahead now, checked again when it's pressed.
  def blocked
    return nil unless change.waiting_for_approval?

    @blocked ||= change.volume_in_use || change.rebuild_unconfirmed || unreached || change.move_refusal || change.rail_move_refusal || change.rename_refusal || change.root_deletion_refusal || change.put_back_refusal || change.system_refusal || change.stranger_refusal || change.reach_refusal
  end

  def power_off_at = change.volume_powered_off_at

  # The worker no longer starts the instance by itself, so its power is confirmed before anything else (Try again would
  # be refused until then).
  def confirm_power_first? = power_off_at.present? && power_off_at <= RESTORES.ago

  def try_again? = !change.rejecting? && (change.plan_again? || unreached.present?) && !confirm_power_first? && !change.put_back?

  # Its check never got into the instance: it is checked again, not approved.
  def unreached
    return @unreached if defined?(@unreached)

    @unreached = change.unreached_check
  end

  # What must be put back before it can be tried again, or nil (APPLY-MAIN).
  def put_back_first
    return @put_back_first if defined?(@put_back_first)

    @put_back_first = (PutBackFirst.for(change) if change.failed? && change.put_back_root && untouched?)
  end

  # Where to read how to let the console in, when that is what stopped it.
  def guide = cause&.guide || Runs::Reach.guide(unreached || (change.failure if change.failed?))

  # Whether a moved rebuild's instance still has the SSH key that no run has trusted: only its own volumes run could have,
  # so the old one is to be forgotten by hand before the worker connects again. Nothing records that it was.
  def forget_key? = change.kind == "rebuild" && change.host_key_retrust_at.present? && steps.moved? && (past.nil? || (past == :moved && change.services_plan_hash.nil?))

  # The instances the approval lets the worker power off.
  def power_off_names = change.plan_facts&.fetch("power_off", nil).presence

  # The tenant the change is in: its root's, or for a network change the tenant it is about, its last rule's removal
  # included. nil when it is about none.
  def tenant
    return (change.put_back_kept.first if change.put_back_kept.one?) if change.puts_back_several?
    return change.online["tenant"] if change.online?
    return change.root unless Tenants::Roots.system?(change.root)

    change.tenant_key || change.tenant_access_entries.keys.first || change.files.first.to_h.dig("access", "state", "tenant")
  end

  # Every tenant it is about: the one it is in, those whose roots it changes, and the one it moves from.
  def tenants = [ tenant, change.source_root, *(change.puts_back_several? ? change.put_back_kept : change.roots), *change.reach_rules.map { _1["tenant"] } ].compact.uniq

  def undone? = change.superseded? && change.superseded_by_id.nil? && change.kind == "move"

  # The change an apply waits for, from the run its wait names.
  def behind
    return nil unless change.apply_wait == "behind"

    Run.find_by(id: change.apply_run.ci_wait["said"].to_s[/#(\d+)/, 1])&.change_request
  end

  # What the worker is doing, in one line.
  def progress
    return "Waiting for an earlier change to finish." if change.apply_wait == "behind"
    return change.apply_run.ci_wait["said"] if %w[reboot switch docker runs].include?(change.apply_wait)
    return "Waiting for tests to pass.#{' Nothing has been done yet.' if untouched?}" if change.apply_wait
    return "Checking once more before anything is touched." if !change.merged? && !change.of_main? && untouched?
    return MOVE_DOING.fetch(change.move_step.to_s).call(self) if change.kind == "move"
    return RAIL_MOVE_DOING.fetch(change.move_step.to_s).call(self) if change.moves_rail?
    return "#{@name} was shut down for this, and is started again after it." if power_off_at

    "Working on it."
  end

  # Whether nothing was touched, as far as is recorded: never said otherwise (ChangeRequest#untouched?, #start_lost?).
  def untouched? = change.untouched? && !lost?

  # What rejecting it means for what was done already.
  def reject_words
    return "#{change.volume_name} stays attached to #{@name}." if detach
    return "Nothing will be done." if untouched? && !change.merged?
    return "It was reverted already." if change.undone_add?
    return "Volume #{volume} stays as it is." if change.put_back?
    return "The change stays saved but isn't carried out." if untouched?

    "The rest isn't carried out. #{already_done}"
  end

  def rejected_words
    return detach.rejected if detach
    return "Nothing was done." if untouched? && !change.merged?
    return "It wasn't carried out." if untouched? && change.attached_delete # its merge may have been reverted since
    return "The change stays saved but isn't carried out." if untouched?

    "It isn't carried out any further. #{already_done}"
  end

  def already_done = change.touched_at ? "What was done already stays done." : "Anything done already stays done."

  # Its sentences about power, whatever state the change is in.
  def power_sentence
    return "The disk grew to #{change.grown_to} GB. #{@name} is still off." if known_off? && change.failure.to_s.include?("the volume was grown")

    return "#{@name} is still off." if known_off?

    "#{@name} was shut down at #{power_off_at.utc.strftime('%-d %b %H:%M UTC')} for this change, and isn't known to be on again."
  end

  def made = "#{@name} is #{change.kind == 'rebuild' ? 'rebuilt' : 'created'}"

  def volume = File.basename(change.volume_path.to_s, ".vmdk")

  def name = @name

  # What a rename's Try again does, once nothing of it is left to plan (RenameChange#rename_left).
  def rename_left
    return "Does what is left." if change.left_tunnels.any? && change.hostname_left?

    change.hostname_left? ? "Only changes the hostname." : "Only updates the #{'tunnel'.pluralize(change.left_tunnels.size)}."
  end

  # A move's step in progress, and one that failed, by the last step done.
  MOVE_DOING = {
    "" => ->(page) { "Connecting #{page.name} to #{page.change.target_label}'s network." }, "target_applied" => ->(page) { "Releasing it from #{page.change.source_label}." },
    "forgotten" => ->(_) { "Moving its outbound rules." }, "network_applied" => ->(page) { "Restarting #{page.name}." }, "restarted" => ->(_) { "Waiting for its new address." },
    "addressed" => ->(_) { "Updating its DNS name." }, "dns" => ->(_) { "Moving its services, backups and history." }, "done" => ->(_) { "Finishing." }
  }.freeze
  MOVE_FAILED = {
    "" => ->(page) { "Couldn't connect #{page.name} to #{page.change.target_label}" }, "target_applied" => ->(page) { "Couldn't release #{page.name} from #{page.change.source_label}" },
    "forgotten" => ->(page) { "Couldn't move #{page.name}'s outbound rules" }, "network_applied" => ->(page) { "Couldn't restart #{page.name}" },
    "restarted" => ->(page) { "#{page.name} has no new address" }, "addressed" => ->(page) { "Couldn't update #{page.name}'s DNS name" },
    "dns" => ->(page) { "Couldn't move #{page.name}'s services, backups and history" }, "done" => ->(page) { "#{page.title.now} didn't finish" }
  }.freeze
  MOVE_NOW = {
    "target_applied" => ->(page) { "#{page.name} is on #{page.change.target_label}'s network, and still recorded in #{page.change.source_label} too." },
    "forgotten" => ->(page) { "#{page.name} is in #{page.change.target_label}. Its outbound rules may be partly moved." },
    "network_applied" => ->(page) { "#{page.name} is on #{page.change.target_label}'s network, with its rules, and not known to have restarted." },
    "restarted" => ->(page) { "#{page.name} is on #{page.change.target_label}'s network and restarted, but isn't known to have an address there." },
    "addressed" => ->(page) { "#{page.name} has its new address. Its DNS name may still have the old one." },
    "dns" => ->(page) { "#{page.name} is running in #{page.change.target_label}. The console still lists it in #{page.change.source_label}." },
    "done" => ->(_) { "Every step is done, but the console didn't record it." }
  }.freeze

  # The same for a move to another rail of its tenant (RailMoveChange).
  RAIL_MOVE_DOING = {
    "" => ->(_) { "Closing what no longer holds." }, "closed" => ->(page) { "Moving #{page.name} to the #{page.change.rail_to} rail." }, "carded" => ->(page) { "Restarting #{page.name}." },
    **MOVE_DOING.slice("restarted", "addressed", "done"), "dns" => ->(page) { page.change.opens_to_it? ? "Opening what is new, 10 minutes after its address changed." : "Opening what is new." }
  }.freeze
  RAIL_MOVE_FAILED = {
    "" => ->(page) { "Couldn't close what no longer holds for #{page.name}" }, "closed" => ->(page) { "Couldn't move #{page.name} to the #{page.change.rail_to} rail" }, "carded" => MOVE_FAILED["network_applied"],
    **MOVE_FAILED.slice("restarted", "addressed", "done"), "dns" => ->(page) { "Couldn't open what is new for #{page.name}" }
  }.freeze
  RAIL_MOVE_NOW = {
    "" => ->(page) { "#{page.name} is still on the #{page.change.rail_from} rail. Some of what the move closes may be closed already." },
    "closed" => ->(page) { "What the move closes is closed. #{page.name} may still be on the #{page.change.rail_from} rail." },
    "carded" => ->(page) { "#{page.name} is on the #{page.change.rail_to} rail, and not known to have restarted." },
    "restarted" => ->(page) { "#{page.name} is on the #{page.change.rail_to} rail and restarted, but isn't known to have an address there." },
    **MOVE_NOW.slice("addressed", "done"), "dns" => ->(page) { "#{page.name} runs on the #{page.change.rail_to} rail. What is new there may not be open yet." }
  }.freeze

  private

  # What the page says of the state it is in, before why (notice).
  def said_notice
    return if change.legacy?

    if change.waiting_for_approval? then waiting_notice
    elsif change.failed? then failed_notice
    elsif data_move&.down? then Notice.new(tone: "warn", now: "#{data_move.service} is stopped for the last changes.", why: nil)
    elsif detach&.file_gone then Notice.new(tone: "warn", now: detach.file_gone, why: nil)
    elsif past? then past_notice
    elsif stopped then stopped_notice
    elsif power_off_at && !change.applying? then power_notice
    end
  end

  # Put it back found everything as it should be: what was asked for is so (Runs::ChangeRequestWork).
  def needless? = change.puts_back? && change.failure.to_s.downcase.start_with?("there is nothing to put back")

  # The kinds whose later change of the same file doesn't say itself that it took this one's place (ChangeRequest::SUPERSEDABLE_KINDS).
  def remade? = !ChangeRequest::SUPERSEDABLE_KINDS.include?(change.kind) && @history.made_again?(change)

  # Whether the instance it was for is gone, and with it all that the change may have half done.
  def instance_left?
    return false if @name.blank? || %w[request tenant_root access_list].include?(change.kind) || ChangeRequest::NETWORK_KINDS.include?(change.kind)
    return false if ChangeRequest::VOLUME_CHANGE_KINDS.include?(change.kind) && !change.attached_volume?

    !@history.instance?(change.source_root || change.root, change.renamed_from || @name) && !volume_left?
  end

  # Whether it may have disconnected a volume that is still there, which doesn't go with its instance: a Delete's until its
  # disk is gone, a Detach's while the instance is still said to have it.
  def volume_left? = %w[volume_delete volume_detach].include?(change.kind) && !change.untouched? && @history.volume_left?(change)

  def applied_status
    return [ "ok", "Done" ] if @done
    return [ "off", "Not finished" ] if past?
    return [ "bad", "Needs attention" ] if stopped
    return [ "run", "In progress" ] if following?
    return [ "held", "Waiting for #{@name}" ] if ungrown?

    fleet_attention? ? [ "bad", "Needs attention" ] : [ "ok", "Done" ]
  end

  # The fleet agent uninstalled before the rest failed: that part is done.
  def agent_gone? = change.removes_agent? && change.fleet_state.present?

  # The worker said the instance is off, rather than that it may be.
  def known_off? = change.failure.to_s.match?(/\A#{Regexp.escape(@name)} is powered off:/)

  # A rebuild's apply that destroyed the instance and didn't create the new one (Runs::VolumeSequence#rebuild_failed!).
  def instance_gone? = change.kind == "rebuild" && change.failure.to_s.start_with?("#{@name} is gone:")

  def failed_headline
    return "#{@name} is gone" if instance_gone?
    return "Couldn't start #{@name}" if power_off_at && known_off? && !confirm_power_first?
    return "#{@name} may be off" if power_off_at
    return "The fleet agent is gone from #{@name}" if agent_gone?
    return (change.moves_rail? ? RAIL_MOVE_FAILED : MOVE_FAILED).fetch(change.move_step.to_s).call(self) if change.resume?
    return title.now if change.checks_main? && !change.plan_again?
    return "#{title.now} can't go ahead" unless attention?
    return "Couldn't #{steps.stopped.failing}" if copy_stopped?
    return "Couldn't check this change" if change.replan?
    return "#{title.now} didn't finish" if change.online? && change.merged?
    return "Allow list #{change.access_list['name']} is half saved" if change.unfinished_save?
    return "#{title.now} didn't finish" if data_move&.moved? || (data_move&.cancel? && change.merged?)
    return "Couldn't #{steps.stopped.failing}" if steps.stopped && !UNNAMED.include?(steps.stopped.name)
    # Not "Put shop back as it should be stopped".
    return "Couldn't #{title.now.sub(/\APut/, 'put')}" if change.puts_back?

    change.merged? ? "#{title.now} didn't finish" : "#{title.now} stopped"
  end

  # Steps whose failure isn't the headline: the checks, and a start that didn't finish while the instance is on (its power
  # record says when it may be off, above).
  UNNAMED = %w[final_checks start_instance].freeze

  def failed_notice
    why = change.failure
    return Notice.new(tone: known_off? && !confirm_power_first? ? "bad" : "warn", now: power_sentence, why:) if power_off_at
    return Notice.new(tone: "bad", now: put_back_first.now, why: put_back_first.why(again: try_again?)) if put_back_first
    return Notice.new(tone: attention? || unanswered? ? "bad" : "info", now: failed_now, why: why.to_s.upcase_first) if change.puts_back?
    return Notice.new(tone: attention? || unanswered? ? "bad" : "info", now: failed_now, why:) unless change.resume?

    Notice.new(tone: "bad", now: move_now, why:)
  end

  def failed_now
    return detach.now if detach && attention?
    return "It was reverted, so there's nothing left of it. Reject this change." if change.undone_add?
    return "Volume #{volume} is on #{@name} on main again. Reject this change." if change.put_back?
    return "The rebuild stopped after the old instance was removed. Its volumes are kept. Try again creates the new one." if instance_gone?
    return "The rest didn't finish." if agent_gone?
    return "The console lost track of this change: it may be done already. Check main before you try again." if lost? && change.touched_at.nil?
    return data_move.now if copy_stopped? || (data_move && attention? && change.merged?)
    return "Nothing was changed on #{@name}." if untouched? && Runs::Reach.said(change.failure)
    return nothing_done if change.replan?
    return "#{nothing_done}#{' Check and approve again from its Services tab.' unless untouched?}" if change.checks_main?
    return nothing_done if change.puts_back?
    return "#{'Something else changed it first. ' if change.failure.to_s.include?('conflicts with main')}#{nothing_done} Make the change again." unless attention?
    return "Some hostnames may already use the new addresses. Other changes to them wait until this is finished." if change.unfinished_save?
    return not_online if change.online? && change.merged?
    return "Nothing was touched.#{' Try again finds out where it stopped.' unless change.merged?}" if untouched?
    return RENAME_NOW.fetch(change.rename_step.to_s).call(change) if change.kind == "rename" && change.merged?
    # A Delete disconnects its volume before the merge, so it may have got that far.
    return "Volume #{volume} may be disconnected from #{@name}, and nothing else was touched. Try again finds out where it stopped." if !change.merged? && disconnects?

    [ partly_changed, ("Volume #{volume} #{change.failure.to_s.start_with?("couldn't unmount") ? 'may be' : 'is'} disconnected from #{@name}." if disconnects?) ].compact.join(" ")
  end

  # A hostname that is to move from another tunnel is served there until it does. Its record moves in the last step.
  def not_online
    host = change.online["hostname"]
    return "#{host} isn't online yet." unless change.takes_over.key?(host) && steps.to_a.none? { _1.name == "update_tunnel" && _1.state != :next }

    "#{host} is still on its other tunnel#{', now behind its sign-in' if change.signed_in?}."
  end

  # What is true of a rename that stopped after its merge, by the last step done.
  RENAME_NOW = {
    "" => lambda do |change|
      had = [ ("its new name in vSphere" if change.name_changes?), ("its new DNS name" if change.dns_changes?) ].compact.join(" and ")
      "#{change.renamed_from} keeps running, and may already have #{had}.#{" #{change.dns_from} may have stopped working." if change.dns_changes?}"
    end,
    "renamed" => ->(change) { "#{RENAME_DONE.call(change)}. Access rules for it may not work until this is finished." }
  }.freeze
  RENAME_DONE = ->(change) { change.name_changes? ? "#{change.renamed_from} is #{change.instance_name} now" : "#{change.instance_name} has its new DNS name" }

  def past_notice
    now = case past
    when :gone then "#{change.kind == 'tenant' ? Tenants::Roots.label(change.tenant_key) : @name} is gone, so there's nothing left to do here."
    when :no_docker then "#{@name} has no Docker any more, so there's nothing left to do here."
    when :rebuilt then "#{@name} was rebuilt #{'again ' if change.kind == 'rebuild'}since, so there's nothing left to do here."
    else change.services_plan_hash ? "#{@name} moved since, and its services were applied there, so there's nothing left to do here." : "#{@name} moved since, so this can't be tried again."
    end
    Notice.new(tone: "info", now:, why: (stopped_why if stopped))
  end

  # What is true of an applied rename that has something left.
  def rename_left_now
    still = "still calls itself #{change.other_hostname}" if change.other_hostname
    return "The rename is done everywhere but on the instance itself#{", which #{still}" if still}." if change.left_tunnels.empty?

    "#{RENAME_DONE.call(change)}, but #{change.left_hostnames.to_sentence} may not work until this is finished#{", and #{change.instance_name} #{still}" if still}."
  end

  # A run that follows the apply failed, or couldn't be started: what is done stays done.
  def stopped_notice
    return Notice.new(tone: "bad", now: rename_left_now, why: change.failure) if change.kind == "rename"

    Notice.new(tone: "bad", now: STOPPED.fetch(stopped.name, ->(_) { "This step didn't finish." }).call(self), why: stopped_why)
  end

  def stopped_why
    run = stopped.run
    return run.failure_said || run.failure_text if run

    stopped.note ? "Another run was already going, and it may have started without this change." : "The worker couldn't start it."
  end

  STOPPED = {
    "install_services" => ->(page) { "#{page.made}, but its services aren't all installed." }, "check_volumes" => ->(page) { "#{page.made}, but its #{page.steps.moved? ? 'services may not be installed' : 'volumes may not be mounted'}." }, # one with volumes doesn't move
    "set_up_volume" => ->(page) { "It's attached to #{page.steps.name_now}, but may not be mounted." }, "grow_filesystem" => ->(page) { "The disk grew to #{page.change.grown_to} GB, but its filesystem #{page.stopped.note ? 'may not have' : "didn't"}." },
    "grow_root" => ->(page) { "The disk grew to #{page.change.files.first.dig('write', 'disk_gb')} GB, but its filesystem #{page.stopped.note ? 'may not have' : "didn't"}." },
    "restart_containers" => ->(page) { "#{page.steps.name_now} is in #{Tenants::Roots.label(page.steps.tenant)}. Its containers may still use the old network settings." },
    "assign_interface" => ->(page) { "Its network is there, but has no interface yet." }, "unassign_interface" => ->(page) { "Its rules are gone, but its interface may still be assigned." }
  }.freeze

  def lost?
    return @lost if defined?(@lost)

    @lost = change.start_lost?
  end

  def nothing_done = untouched? ? "Nothing was done." : partly_changed

  def disconnects? = change.kind == "volume_delete" && change.attached_volume?

  def partly_changed = "It failed partway, so #{subject} may be partly changed."

  def subject
    return (at = steps.stopped&.subject) ? Tenants::Roots.label(at) : "some of its tenants" if change.puts_back_several?
    return Tenants::Roots.label(change.root) if change.puts_back?
    return "the firewall" if (ChangeRequest::NETWORK_KINDS.include?(change.kind) && change.kind != "tenant") || change.opens_reach? # its rules come before all else

    change.kind == "tenant" ? Tenants::Roots.label(change.tenant_key) : @name.presence || "it"
  end

  # Step 1 says what is where from what the worker read of the target's state after it failed.
  def move_now
    return "#{@name} is on #{change.moves_rail? ? "the #{change.rail_to} rail" : "#{change.target_label}'s network"}, but vSphere wouldn't restart it. Restart it yourself if you haven't already, then resume." if steps.restart_by_hand?
    return RAIL_MOVE_NOW.fetch(change.move_step.to_s).call(self) if change.moves_rail?
    return MOVE_NOW.fetch(change.move_step).call(self) if change.move_step
    return "#{@name} is still in #{change.source_label}. Nothing moved." if change.move_target_state == []

    change.move_target_state.nil? ? "#{@name} may be recorded in both #{change.source_label} and #{change.target_label}: that couldn't be read." : "#{@name} is recorded in both #{change.source_label} and #{change.target_label}."
  end

  def power_notice = Notice.new(tone: "warn", now: power_sentence, why: nil)

  # A refusal before the apply did anything, by what the worker wrote (Runs::ApplyJob).
  REFUSALS = [
    [ /\A.+ failed on pull request #\d+:/, "Tests failed" ],
    [ /\A.+ (?:was|were) cancelled on pull request #\d+:/, "Tests were cancelled" ],
    [ /\ACI hasn't started on /, "Tests never started" ],
    [ /\A(?:.+ (?:hasn't|haven't) finished on |CI on .+ couldn't be read for |CI hasn't passed on )/, "Tests didn't finish in time" ]
  ].freeze

  def waiting_notice
    return Notice.new(tone: "warn", now: blocked, why: change.failure) if blocked
    return Notice.new(tone: "warn", now: power_sentence, why: change.failure) if power_off_at

    if change.failure.present?
      plain = REFUSALS.find { |pattern, _| change.failure.match?(pattern) }&.last&.then { "#{_1}, so nothing#{' more' unless untouched?} was done." }
      return Notice.new(tone: "warn", now: plain || (detach ? change.failure : change.failure.upcase_first), why: (change.failure if plain))
    end
    # The plan that waits is an apply's own: something moved since the approval.
    return unless change.plan_run&.job_type.to_s.end_with?("apply")

    now = "Something changed since you approved, so nothing#{' more' unless untouched?} was done. Check it and approve again."
    now = "#{now} Volume #{volume} is disconnected from #{@name} until this is approved." if disconnects? && !untouched?
    Notice.new(tone: "info", now:, why: nil)
  end
end
