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
      true
    end

    # One step of the play. Returns what the script said, with the play's recap, whatever became of it.
    def move_play(change, log, workspace, host, step)
      @moving = true
      @only_copies = %w[copy cancel].include?(step)
      @followed = @run.log_lines.maximum(:position)
      move = change.data_move
      vars = { "postgres_move_step" => step, "postgres_move_id" => change.id, "postgres_move_from_volume" => move["from"].to_s, "postgres_move_to_volume" => move["to"].to_s }
      before = @followed.to_i
      recap = playbook(log, workspace, host, {}, check: step == "check", file: "postgres_move.yml", extra_vars: vars)
      follow_move unless step == "check"
      text = @run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"#{MOVED}%").where("position > ?", before).reorder(position: :desc).pick(:text)
      said = text ? DataMove.said(text, MOVED) : {}
      note_copies!(change, said["copies"])
      [ said, recap ]
    rescue JSON::ParserError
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
      raise Runs::Failure.new("refused", said["why"] || "Whether its data can move couldn't be checked: read the log", plan_again: true) unless recap&.finished? && %w[ready moved].include?(said["state"])

      change.note_data_move!(found: said.slice("bytes", "stops", "waits_for")) if said["state"] == "ready"
      disk = MountMoveRequest.disk(change.data_move["to"])
      @move_summary = said["state"] == "moved" ? "The data is on #{disk} already." : "#{ActiveSupport::NumberHelper.number_to_human_size(said['bytes'])} to move to #{disk}."
      recap
    end

    # The first copy, before the merge, or again after one that stopped: the move makes it itself then.
    def copy_data!(change, run, log)
      return if change.merged?

      steps.start(:copy_data)
      change.note_data_move!(copying: true) # until it is dropped, or has become the data
      on_the_instance(change, run, log) do |workspace, host|
        said, recap = move_play(change, log, workspace, host, "copy")
        next if recap&.finished? && %w[copied moved].include?(said["state"])

        why = said["why"] || (Runs::Reach.words(@reach_problem, change.instance_name) if @reach_problem) || "The data couldn't be copied: read the log"
        refuse_unmerged!(change, "#{why.delete_suffix('.')}. Nothing was merged")
      end
    end

    # The merge, whose failure leaves no copy behind that nobody will use.
    def with_first_copy(change, run, log)
      yield
    rescue Runs::Failure, Integrations::Github::HeadMoved => e
      raise if !change.moves_data? || change.reload.merged? || (e.is_a?(Runs::Failure) && e.reason == "interrupted")

      on_the_instance(change, run, log) { |workspace, host| drop_first_copy(change, log, workspace, host) }
      raise
    end

    # Best effort: the next move drops it too.
    def drop_first_copy(change, log, workspace, host)
      said, = move_play(change, log, workspace, host, "cancel")
      change.note_data_move!(copying: nil) if said["state"] == "cancelled"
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
      said, recap = move_play(change, log, workspace, host, "move")
      if said["state"] == "moved"
        change.note_data_move!(copying: nil)
        change.note_data_move!(kept: { path: said["old"], bytes: said["bytes"] }.compact) if said["old"] && change.data_move["kept"].nil?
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
