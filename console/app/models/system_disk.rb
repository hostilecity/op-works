# What is behind an instance's root filesystem on its system disk (SYSTEM-DISK-GROW), as the guest's own script last said
# (ansible/roles/system_disk): read by the daily size check, and by each run that grows it. Kept on the instance's row, so a
# rename or a move takes it along.
class SystemDisk
  MARKER = "OP_WORKS_DISK ".freeze
  FAILED = "OP_WORKS_DISK_FAILED ".freeze
  # Less than this isn't worth a word: alignment, or a rounding of sizes.
  ROOM = 1.gigabyte

  MOVES_SWAP = "Its swap partition becomes a swap file".freeze

  # The reading a play printed, or nil when it isn't one.
  def self.parse(message)
    found = JSON.parse(message.delete_prefix(MARKER))
    return unless found.is_a?(Hash) && found["unused"].is_a?(Integer) && !found["unused"].negative? && (found["why"].nil? || found["why"].is_a?(String))

    { "layout" => found["layout"].to_s.first(16).presence, "unused" => found["unused"], "why" => found["why"]&.first(300).presence }
  rescue JSON::ParserError
    nil
  end

  def self.record!(tenant:, name:, reading:) = Instance.current.where(tenant:, name:).update_all(system_disk: reading.merge("read_at" => Time.current.iso8601(6)))

  def initialize(instance)
    @instance = instance
    @found = instance.system_disk.to_h
  end

  # Why its filesystem can't be grown, or nil: nothing in the way, or not read yet.
  def why = @found["why"]

  def refusal = why && "Can't grow: #{why}"

  # Whether growing it takes a swap partition out of the way (owner's to know before he asks for it).
  def moves_swap? = @found["layout"] == "swap" && why.nil?

  # Where its filesystem stands since the disk last grew: :growing, :failed, :room (space it doesn't use) or nil.
  def state
    return :growing if run && !run.finished?
    return :failed if run && !run.succeeded? && !full_since?(run)

    :room if @found["unused"].to_i >= ROOM && why.nil?
  end

  # The latest run that grew it, or tried to: this disk, not one from before a rebuild or of an earlier instance of its name.
  def run
    return @run if defined?(@run)

    @run = Run.where(job_type: "system_disk", root: @instance.tenant).where("parameters->>'instance' = ?", @instance.name).order(:id).last
    @run = nil if @run && made_at && @run.created_at < made_at
    @run
  end

  private

  def made_at
    return @made_at if defined?(@made_at)

    @made_at = @instance.instance_file && ChangeRequest.where(kind: %w[request rebuild], state: "applied", root: @instance.tenant, target_path: @instance.instance_file).maximum(:merged_at)
  end

  def full_since?(run) = @found["unused"]&.zero? && @found["read_at"].present? && Time.zone.parse(@found["read_at"]) > run.finished_at
end
