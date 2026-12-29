# What waits while a service's data moves to another disk (MOUNT-MOVE; the owner's "what waits during a move", and the
# worker's part). Asked by the requests, the buttons and the runs as they start.
#
# While it is applying, nothing else touches the instance's disks or its PostgreSQL. After one that stopped once main had
# the new place, until it or a change that cancels it is done, what replaces or changes the data waits, but what may let it
# go on doesn't: a bigger disk, another volume, a backup. One that isn't merged and waits for approval holds nothing. Trying it again, moving it back and starting the instance are never
# held: none of them asks here.
class DataMoveHold
  # The move open on the instance, or nil.
  def self.open_on(tenant, name) = ChangeRequest.pending.find_by(kind: "services", target_path: Generated::ServicesFile.path_for(tenant, name))&.then { _1 if _1.moves_data? }

  def self.applying(tenant, name) = open_on(tenant, name)&.then { _1 if _1.applying? }

  # Why something can't be done now, as a sentence, or nil. stopped: whether a move that stopped after its merge refuses it too.
  def self.refusal(tenant, name, stopped: false)
    if (move = applying(tenant, name))
      doing = DataMovePage.new(move, []).cancel? ? "The move of PostgreSQL's data is being cancelled" : "PostgreSQL's data is moving to another disk"
      return "#{doing} on #{name} (change ##{move.id}): try again once that's done."
    end

    "The move of PostgreSQL's data on #{name} stopped (change ##{unfinished(tenant, name).id}): finish it first." if stopped && unfinished(tenant, name)
  end

  # What finishes a move that main has and the instance hasn't: the move, or the change that took its place.
  def self.unfinished(tenant, name)
    move = Instance.current.find_by(tenant:, name:)&.then { ChangeRequest.unfinished_move(_1) } or return
    move.superseded_by || move
  end

  # The kinds of change that turn an instance off, or change its disks.
  VM_KINDS = (RebootRequest::DOING.keys + ChangeRequest::VOLUME_KINDS + ChangeRequest::VOLUME_PATH_KINDS).uniq.freeze

  # Both waits below are decided under the root's lock (Runs::ApplyJob#take_turn!), so of two at once exactly one is first.
  #
  # The change that this one's apply waits for, or nil: a move that had its turn, for a change of its instance; and the other
  # way round. Put it back is about every instance in its tenant, or in each of them.
  def self.at_work(change)
    return vm_change_at_work(change) if change.moves_data?
    return Instance.current.where(tenant: change.roots).order(:tenant, :name).pluck(:tenant, :name).lazy.filter_map { move_at_work(*_1) }.first if change.puts_back?
    return unless VM_KINDS.include?(change.kind)

    [ change.instance_name, change.try(:renamed_from) ].compact.uniq.product([ change.root, change.source_root ].compact.uniq).each do |name, tenant|
      move = move_at_work(tenant, name) and return move
    end
    nil
  end

  def self.move_at_work(tenant, name)
    move = applying(tenant, name)
    move if move && move.data_move["turn"] == move.apply_run_id && !move.apply_run.finished?
  end
  private_class_method :move_at_work

  def self.vm_change_at_work(move)
    change = RebootBoard.new.change_on(move.root)
    change if change&.puts_back? || (change && VM_KINDS.include?(change.kind) && [ change.instance_name, change.try(:renamed_from) ].include?(move.instance_name))
  end
  private_class_method :vm_change_at_work
end
