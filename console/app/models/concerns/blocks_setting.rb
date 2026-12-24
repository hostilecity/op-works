# The refusals Resize, Rebuild, Move and Retire share (SETTINGS-TAB), each with its short reason (Blocked). The request
# has an instance.
module BlocksSetting
  extend ActiveSupport::Concern

  # Why it can't be done here, or nil: the server's words.
  def refusal(**) = blocked(**)&.message

  private

  def block(message, short, target = nil, lasting: false) = Blocked.new(message:, short:, target:, lasting:)

  def block_open(message, change) = block(message, "[Finish the open change] first", change)

  # Its file gone from main, not created yet, or declared by hand in a way that has no file of its own (for_each).
  def block_absent(message, done)
    return block(message, "Already being removed") unless instance.in_git
    return block(message, "Not created yet") unless instance.in_state

    block(message, "Managed by hand: can't be #{done} here", lasting: true)
  end

  # Its move's tidy change, open or not opened yet (TENANT-MOVE).
  def blocked_by_tidy
    name = instance.name
    if (tidy = ChangeRequest.pending_tidy_for(name))
      return block("#{name}'s move's tidy change (##{tidy.id}) is still open: apply it first.", "[Finish its move] first", tidy)
    end
    return unless (move = ChangeRequest.untidy_move_of(name))

    block("#{name}'s move (##{move.id}) still has its import and removed files on main: open its tidy change from the move's page and apply it first.", "[Finish its move] first", move)
  end

  # A move of its service data that main has and the instance hasn't (MOUNT-MOVE): that data may still be on the disk that
  # goes, whatever main says.
  def blocked_by_unfinished_move
    move = ChangeRequest.unfinished_move(instance) or return
    open = move.superseded_by || move
    block("The move of PostgreSQL's data on #{instance.name} isn't finished (change ##{open.id}): finish it, or move it back, first.", "[Finish the move of its data] first", open)
  end

  # A move holding one of these roots (keys), but except, the move itself.
  def blocked_by_hold(keys, except: nil)
    held = ChangeRequest.hold_refusal(keys, except:) or return
    holder = RootHold.on(keys).change_request
    block(held, "[Finish the #{{ 'rename' => 'rename', 'volume_detach' => 'detach' }.fetch(holder.kind, 'move')} under way] first", holder)
  end

  # A move of its service data under way (MOUNT-MOVE).
  def blocked_by_data_move
    held = DataMoveHold.refusal(instance.tenant, instance.name) or return
    block_open(held, DataMoveHold.applying(instance.tenant, instance.name))
  end

  # Its rebuild's backup, which holds the instance and its volumes (VOLUME-REBUILD).
  def blocked_by_backup
    held = RebuildRequest.hold_refusal(instance) or return
    block(held, "[Being backed up] for a rebuild", RebuildRequest.backing_up(instance))
  end
end
