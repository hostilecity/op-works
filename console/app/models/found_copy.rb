# An old copy of a service's data (MOUNT-MOVE) that no change here has kept: found on an instance's disk by the daily size
# check, by the name a move gives it. Stands beside the changes in ChangeRequest.kept_copies, and answers as one does.
#
# id: the move's number, in its name. volume: the one it is on, or nil for the system disk. kept_at: when it got its name.
FoundCopy = Data.define(:instance, :id, :path, :bytes, :volume, :kept_at) do
  def self.marker = "OP_WORKS_OLD_COPIES "

  # The list a play printed, or nil when it isn't one.
  def self.parse(message)
    found = JSON.parse(message.delete_prefix(marker))
    found.map { |copy| copy.slice("id", "path", "bytes", "kept_at") } if found.is_a?(Array) && found.all? { shape?(_1) }
  rescue JSON::ParserError
    nil
  end

  def self.shape?(copy)
    copy.is_a?(Hash) && copy.values_at("id", "bytes", "kept_at").all? { _1.is_a?(Integer) && _1.between?(0, (2**63) - 1) } &&
      copy["path"].is_a?(String) && copy["path"].match?(%r{\A(?:/[a-z0-9-]+)+\.moved-#{copy['id']}\z})
  end

  # Kept with the reading: on the change that made each, when there is one that hadn't been told, and all on the instance.
  def self.record!(tenant:, name:, copies:)
    instance = Instance.current.find_by(tenant:, name:) or return
    moves = ChangeRequest.data_moves(instance)
    copies.each do |copy|
      change = moves.find_by(id: copy["id"])
      change.note_data_move!(kept: copy.slice("path", "bytes")) if change && change.data_move["kept"].nil?
    end
    instance.update_columns(old_copies: copies)
  end

  # Those no change of the instance's made.
  def self.on(instance)
    known = ChangeRequest.data_moves(instance).where(id: instance.old_copies.pluck("id")).pluck(:id)
    instance.old_copies.reject { known.include?(_1["id"]) }.map { of(instance, _1) }
  end

  def self.of(instance, copy)
    new(instance:, id: copy["id"], path: copy["path"], bytes: copy["bytes"], volume: copy["path"][%r{\A/srv/([^/]+)/}, 1], kept_at: Time.zone.at(copy["kept_at"]))
  end

  def root = instance.tenant

  def instance_name = instance.name

  def data_move = { "service" => "postgres", "input" => "data_volume", "from" => volume, "kept" => { "path" => path, "bytes" => bytes } }

  def removed! = instance.update_columns(old_copies: instance.reload.old_copies.reject { _1["id"] == id && _1["path"] == path })
end
