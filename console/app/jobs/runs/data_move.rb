module Runs
  # Moving a service's data to another disk of its instance (MOUNT-MOVE, FR-7.3), in the services change that records its new
  # place (MountMoveRequest): ansible/postgres_move.yml, whose script on the instance does the work and says how a move that
  # is cut off ends there.
  #
  # 1. The propose run checks that it can move, and changes nothing.
  # 2. The apply makes the first copy while the service runs, before the merge: when that fails, nothing is merged.
  # 3. Merged, it stops the service, copies the rest, checks the copy, switches and starts it. Until the new place is
  #    accepted, any failure goes back to the old one, so main then names a place the data isn't in: Plan again moves it, or
  #    a move back takes the change's place (MountMoveRequest).
  # 4. The service's role is applied, which finds everything as the move left it.
  #
  # Tried again, each part looks at the instance first: data that has moved isn't moved again.
  module DataMove
    MOVED = "OP_WORKS_POSTGRES_MOVE ".freeze
    MOVING = "OP_WORKS_POSTGRES_MOVING ".freeze
    MOVED_TAGS = %w[postgres].freeze
    # The change's step for what the script says it is doing.
    STEPS = { "copying" => :copy_data, "stopping" => :stop_service, "finishing" => :copy_changes, "starting" => :start_moved }.freeze
    # As long as the play waits for the script (ansible/postgres_move.yml).
    MOVE_TIMEOUT = 8.hours

    # How far a run's copy is, { "copied", "of" } in bytes, as the last line it printed of it says, or nil.
    def self.progress(run)
      text = run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"#{MOVING}%copied%").reorder(position: :desc).pick(:text) or return
      said(text, MOVING).slice("copied", "of")
    rescue JSON::ParserError
      nil
    end

    # What the script does now, as the last line says it ("copying", "comparing", "waiting"...), or nil.
    def self.doing(run)
      text = run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"#{MOVING}%").reorder(position: :desc).pick(:text) or return
      said(text, MOVING)["doing"]
    rescue JSON::ParserError
      nil
    end

    # What a line of the play's says after marker.
    def self.said(text, marker) = JSON.parse(JSON.parse("{#{text.strip.delete_suffix(',')}}").fetch("msg").delete_prefix(marker))

    # Its first copy went with a change that was rejected, or closed unmerged: dropped by a run of its own (Runs::OldCopyJob).
    def self.left_copy?(change) = change.data_move.to_h["copying"].present?

    private

    def ansible_timeout = @moving ? MOVE_TIMEOUT : super

    # The heartbeat of a command, which also takes the change's steps as the script goes on.
    def command(log, **options)
      return super unless @moving

      Runs::Command.new(log, on_tick: -> { follow_move && @run.beat! }, **options)
    end

    def follow_move
      lines = @run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"#{MOVING}%").where("position > ?", @followed.to_i).order(:position).pluck(:position, :text)
      lines.each do |position, text|
        @followed = position
        STEPS[DataMove.said(text, MOVING)["doing"]]&.then { steps.start(_1) }
      end
      # How far it is, on open pages.
      Turbo::StreamsChannel.broadcast_refresh_later_to("change", @run.parameters["change_request"], :steps) if lines.any?
      true
    end

    # One step of the play. Returns what the script said, with the play's recap, whatever became of it.
    def move_play(change, log, workspace, host, step)
      @moving = true
      @only_copies = %w[copy cancel].include?(step)
      @followed = @run.log_lines.maximum(:position)
      move = change.data_move
      # A cancel copies and stops nothing, whatever it finds: that was approved.
      vars = { "postgres_move_stays" => DataMovePage.new(change, []).cancel?, "postgres_move_step" => step, "postgres_move_id" => change.id, "postgres_move_from_volume" => move["from"].to_s, "postgres_move_to_volume" => move["to"].to_s }
      before = @followed.to_i
      recap = playbook(log, workspace, host, {}, check: step == "check", file: "postgres_move.yml", extra_vars: vars)
      follow_move unless step == "check"
      text = @run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"#{MOVED}%").where("position > ?", before).reorder(position: :desc).pick(:text)
      said = text ? DataMove.said(text, MOVED) : {}
      note_copies!(change, said["copies"])
      [ said, recap ]
    rescue JSON::ParserError
      refuse_cut!(@run, MOVED, [ text.to_s ])
      raise Runs::Failure.new("error", "A line the play printed isn't the shape it prints.")
    ensure
      @moving = @only_copies = false
    end

    # The old copies that are on the instance, each on the change whose move kept it: one that finished by itself, after its
    # connection was lost, had told nobody.
    def note_copies!(change, copies)
      return if copies.nil?

      copies.find { _1["id"] == change.id }&.then { change.note_data_move!(kept: _1.slice("path", "bytes")) if change.data_move["kept"].nil? }
      FoundCopy.record!(tenant: change.root, name: change.instance_name, copies:)
    end

    # Whether it can move now. Kept on the change: how much there is, and what stops with it.
    def check_move!(change, log, workspace, host)
      said, recap = move_play(change, log, workspace, host, "check")
      refuse_unreached!(change.instance_name, plan_again: true)
      raise Runs::Failure.new("refused", refused_words(said, change) || "Whether its data can move couldn't be checked: read the log", plan_again: true) unless recap&.finished? && %w[ready moved].include?(said["state"])

      change.note_data_move!(found: said.slice("bytes", "stops", "waits_for")) if said["state"] == "ready"
      change.note_data_move!(seen: true) if said["state"] == "moved" # it runs from there
      disk = MountMoveRequest.disk(change.data_move["to"])
      @move_summary = said["state"] == "moved" ? "The data is on #{disk} already." : "#{ActiveSupport::NumberHelper.number_to_human_size(said['bytes'])} to move to #{disk}."
      recap
    end

    # The first copy, before the merge, or again after one that stopped: the move makes it itself then.
    def copy_data!(change, run, log)
      return if change.merged?

      steps.start(DataMovePage.new(change, []).cancel? ? :update_services : :copy_data) # nothing to copy
      change.note_data_move!(copying: true) # until it is dropped, or has become the data
      on_the_instance(change, run, log) do |workspace, host|
        said, recap = move_play(change, log, workspace, host, "copy")
        cancel = DataMovePage.new(change, []).cancel?
        next if recap&.finished? && (cancel ? %w[moved] : %w[copied moved]).include?(said["state"])

        ask_as_move_back!(change, run, log, workspace, host, said) if cancel && %w[copied elsewhere].include?(said["state"])
        why = refused_words(said, change) || (Runs::Reach.words(@reach_problem, change.instance_name) if @reach_problem) || "The data couldn't be copied: read the log"
        drop_first_copy(change, log, workspace, host)
        copy_failed!(change, "#{why.upcase_first.delete_suffix('.')}.")
      end
    end

    # The move a cancel was to end has ended by itself, and the data is on the disk it went to. Taking it back copies it and
    # stops the service, which nobody approved: nothing is done, and the change is checked again, as the move back it now is.
    def ask_as_move_back!(change, run, log, workspace, host, said)
      drop_first_copy(change, log, workspace, host)
      why = "The move had ended by itself: PostgreSQL runs from #{DataMovePage.disk(change.data_move['from'])}. This is checked again, to be approved as a move back."
      change.note_data_move!(copying: nil, trying: nil)
      change.update!(state: "failed", failure: why, **ChangeRequest::APPROVAL_CLEARED, replan_head_sha: (change.approved_head_sha unless change.merged?))
      change.plan_again!(actor: run.starter)
      raise Runs::Failure.new("needs_approval", why)
    end

    # Nothing is merged, and its pull request stays open: Try again checks the same head again and asks for a new approval, or
    # the change is rejected (ChangeRequest#replan?). With its approval kept, it would only close (ProposeJob#recover_merge).
    def copy_failed!(change, why)
      change.update!(state: "failed", failure: why.first(1000), **ChangeRequest::APPROVAL_CLEARED, replan_head_sha: change.approved_head_sha)
      change.reopen_taken_back!
      raise Runs::Failure.new("refused", why)
    end

    # The script's own words. The dialog goes by the last measurement, and the script decides: when that is what differs,
    # it says so.
    def refused_words(said, change)
      why = said["why"] or return
      return why unless why.start_with?("Not enough free disk")

      instance = Instance.current.find_by(tenant: change.root, name: change.instance_name)
      free = instance && MountMoveRequest.new(instance:, to: change.data_move["to"]).target&.free
      free ? "#{why}. When it was last measured it had #{ActiveSupport::NumberHelper.number_to_human_size(free)}" : why
    end

    # The merge, whose failure leaves no copy behind that nobody will use.
    def with_first_copy(change, run, log)
      # From the merge on, a worker that stops leaves it unknown how far the instance came, until the script has said.
      change.note_data_move!(trying: true) if change.moves_data?
      yield
    rescue Runs::Failure, Integrations::Github::HeadMoved => e
      raise if !change.moves_data? || change.reload.merged? || (e.is_a?(Runs::Failure) && e.reason == "interrupted")

      on_the_instance(change, run, log) { |workspace, host| drop_first_copy(change, log, workspace, host) }
      raise
    end

    # Best effort: the next move drops it too.
    def drop_first_copy(change, log, workspace, host)
      said, = move_play(change, log, workspace, host, "cancel")
      change.note_data_move!(copying: nil, trying: nil) if said["state"] == "cancelled"
    rescue Runs::Failure => e
      log.console("The first copy wasn't removed (#{e.message}): the next move does it.")
    end

    def on_the_instance(change, run, log)
      in_workspace(run) do |workspace|
        clone(log, workspace)
        yield workspace, ansible_host(log, workspace, change.root, change.instance_name)
      end
    end

    # The move itself. What it kept is on the change before the role is applied, which may still fail.
    def move_data!(change, log, workspace, host)
      change.note_data_move!(trying: true)
      said, recap = move_play(change, log, workspace, host, "move")
      ask_as_move_back!(change, @run, log, workspace, host, said) if said["state"] == "elsewhere"
      change.note_data_move!(trying: nil) if said["state"]
      if said["state"] == "moved"
        change.note_data_move!(copying: nil, moved: { at: Time.current.iso8601, seconds: said["seconds"] }.compact)
        change.note_data_move!(kept: { path: said["old"], bytes: said["bytes"] }.compact) if said["old"] && change.data_move["kept"].nil?
        log.console("The unfinished copy of the move this cancels wasn't removed (#{said['left'].to_sentence}): the next move does it.") if said["left"].present?
        log.console("#{said['came'].to_sentence} started during the move.") if said["came"].present?
        log.console("#{said['replaced'].to_sentence} stayed stopped: a deploy put another in its place.") if said["replaced"].present?
        log.console("#{said['not_started'].to_sentence} didn't start again: start #{said['not_started'].one? ? 'it' : 'them'} by hand.") if said["not_started"].present?
        return if recap&.finished?
      end
      drop_first_copy(change, log, workspace, host) if said["state"] == "refused"
      raise Runs::Failure.new("check_failed", "#{said['why'].delete_suffix('.')}.") if said["why"]
      raise Runs::Failure.new("check_failed", "The move was cut off on #{change.instance_name}, and its data is where it was.") if said["state"] == "back"

      # The script goes on by itself, whatever became of the connection.
      raise Runs::Failure.new("check_failed", "#{change.instance_name} stopped answering during the move. The move ends there by itself: try again to see how it ended.")
    end
  end
end
