# What a move of a service's data (MOUNT-MOVE; mockups mount-move-*.html) says of where it stands: on its change's page, on
# the Disks tab and on PostgreSQL's. From what the worker recorded, never a guess: when that doesn't say where the data
# is, neither does this. steps: the change's (ChangeSteps::Step), those its latest apply took.
class DataMovePage
  # The steps in which the service is down.
  DOWN = %w[stop_service copy_changes start_moved].freeze

  attr_reader :change

  def initialize(change, steps)
    @change = change
    @move = change.data_move
    @steps = steps
  end

  def service = (@service ||= Volume.recorded_catalog&.entries&.dig(@move["service"])&.title || @move["service"])

  def data = "#{service}'s data"

  # "orders", or "the system disk".
  def from = self.class.disk(@move["from"])

  def to = self.class.disk(@move["to"])

  def self.disk(volume) = volume || "the system disk"

  # How much there is, as the instance measured it, or nil before its check.
  def bytes = @move.dig("kept", "bytes") || @move.dig("found", "bytes")

  # "18 of 41 GB" while the first copy goes on, or where it stopped; nil when that isn't known.
  def copied
    return @copied if defined?(@copied)

    @copied = @change.apply_run && Runs::DataMove.progress(@change.apply_run)&.then { self.class.part(_1["copied"], _1["of"]) }
  end

  # "18 of 41 GB", or "900 MB of 41 GB".
  def self.part(some, all)
    some, all = [ some, all ].map { size(_1) }
    some.split.last == all.split.last ? "#{some.split.first} of #{all}" : "#{some} of #{all}"
  end

  def self.size(bytes) = ActiveSupport::NumberHelper.number_to_human_size(bytes)

  # What the script does beside the steps, both of them in Copy the data: "Checking the copy", or "Waiting for web-run".
  def aside
    return @aside if defined?(@aside)

    doing = Runs::DataMove.doing(@change.apply_run) if @change.applying? && @change.apply_run
    @aside = case doing
    when "comparing" then "Checking the copy"
    when "waiting" then "Waiting for #{@move.dig('found', 'waits_for').presence&.to_sentence || "a container that uses #{service}"}"
    end
  end

  # Ends a stopped move whose data is still where it was (MountMoveRequest): only main changes, unless its check found that
  # there is data to move back after all.
  def cancel? = @move["cancels"].present? && @move["found"].blank?

  # Where the data is, as far as is recorded: a volume's name, or nil for the system disk.
  def place = @move[there? || cancel? ? "to" : "from"]

  # It answered from its new place, and runs there whatever became of the rest. An old copy that the move kept says so too.
  def moved? = @move["moved"].present? || @move["kept"].present?

  # Whether the service is down for the last changes now.
  def down? = @change.applying? && !moved? && @steps.any? { DOWN.include?(_1.name) && _1.state == :running }

  # What a step adds to its name, or nil.
  def note(step)
    case [ step.name, step.state ]
    in [ "final_checks", :done ] then "#{@move['to'] || 'The system disk'} has room" if bytes
    in [ "copy_data", :running ] then [ aside || copied, "#{service} is running" ].compact.join(". ")
    in [ "copy_data", :done ] then bytes && self.class.size(bytes)
    in [ "copy_data", :failed ] then copied
    in [ "start_moved", :done ] then @move.dig("moved", "seconds")&.then { "It was stopped for #{lasted(_1)}" }
    in [ name, :failed ] if DOWN.include?(name) && !moved? && back? && stopped_seconds then "#{service} was stopped for #{lasted(stopped_seconds)}"
    else nil
    end
  end

  # Where the data is, now that it stopped.
  def now
    return "#{service} runs from #{to}, as before." if cancel? && @move["seen"] && !unknown?
    return "#{data} moved: it runs from #{to}. The rest didn't finish." if moved? && !cancel?
    return "It isn't known yet how it ended. #{service} runs from #{from} or #{to}." if unknown? || cancel?
    return "Nothing moved. #{service} still runs from #{from}." unless @steps.any? { DOWN.include?(_1.name) && _1.state != :next }
    return "Nothing moved. #{service} runs from #{from} again." if back?

    where = if there? then to elsif @change.failure.to_s.include?(NOT_BACK) then from end
    "#{service} may be stopped. Its data is on #{where ? "#{where}, whole" : "#{from} or #{to}"}."
  end

  # Its worker stopped before the script had said how it ended, after the merge.
  def unknown? = @change.failure.to_s.include?(LOST) || (@change.merged? && @move["trying"].present?)

  # As the worker's failure says it (Runs::DataMove, ansible/roles/postgres/files/opw-postgres-move.py).
  LOST = "stopped answering during the move".freeze
  BACK = /again, as before\b|and its data is where it was\b/

  # It couldn't be started again: on the disk it was on, or on the new one, which had been accepted.
  NOT_BACK = "couldn't be started again from".freeze
  NOT_THERE = "couldn't be started from".freeze

  # Whether the data is on the new disk, as far as is recorded.
  def there? = moved? || @change.failure.to_s.include?(NOT_THERE)

  def back? = @change.failure.to_s.match?(BACK)

  private

  # From when it was about to stop until the step that failed had ended, by which it had been started again.
  def stopped_seconds
    from = @steps.find { _1.name == "stop_service" }&.started_at
    till = @steps.find { _1.state == :failed }&.finished_at
    (till - from).round if from && till
  end

  def lasted(seconds) = seconds < 60 ? "#{seconds} #{'second'.pluralize(seconds)}" : "#{seconds / 60}m #{seconds % 60}s"
end
