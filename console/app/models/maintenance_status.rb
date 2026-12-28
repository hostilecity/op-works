# What visitors of one instance's hostnames get now, and what the console may say of it (INSTANCE-MAINTENANCE, "What counts as
# switched"). It is on or off only where a tunnel's instance showed all of it: the name in its record, cloudflared started
# after the configuration was written, the tunnel connected and the page answering. Anything less isn't known.
class MaintenanceStatus
  # One tunnel's part. actual: :on, :off, :silent (on, and the page doesn't answer), :down (the tunnel isn't connected) or
  # :unknown. switch: the latest one there. sent: what visitors get while it is on (MAINTENANCE-JSON): nil for the page, a
  # digest for JSON (MaintenanceAnswer), or :other for what its record doesn't say.
  Side = Data.define(:tunnel, :hostnames, :actual, :switch, :sent) do
    def name = tunnel.instance.name
  end

  # What a tunnel's read must show before anything is made of the names it has.
  def self.certain?(found) = found.to_h.values_at("matches", "loaded", "ready").all?(true) && found["file"] != "unreadable"

  attr_reader :name

  def initialize(name, board = MaintenanceBoard.new)
    @name = name
    @board = board
  end

  # The tunnels that route to it, have it in maintenance by either account, or were last asked to.
  def sides
    @sides ||= @board.tunnels.filter_map do |tunnel|
      hostnames = tunnel.hostnames(name)
      switch = @board.switch(name, tunnel)
      actual, sent = actual_on(tunnel, switch)
      Side.new(tunnel:, hostnames:, actual:, switch:, sent:) if hostnames.any? || actual != :off || copied?(tunnel) || switch&.under_way?
    end
  end

  def routed? = sides.any? { _1.hostnames.any? }

  # In the order that matters: what goes on, then what is wrong, then what is so. nil: nothing to say.
  def state
    @state ||= [ find_state ]
    @state.first
  end

  # The turn of the latest press.
  def turn = latest.first&.turn

  # It is in maintenance as far as anyone knows, so it can be turned off.
  def on? = %i[on partly turning_off off_failed silent changing change_failed other].include?(state)

  def unclear? = %i[unknown differ tunnel_down silent other].include?(state)

  # For which one status line has the buttons.
  def failed? = %i[on_failed off_failed partly change_failed].include?(state)

  # It is on, so what visitors get is all that turning it on would change.
  def changes? = %i[on changing change_failed other].include?(state)

  # The JSON that the console has it send, or nil for the page; what the latest press asked for; and the last JSON.
  def answer = (copy.sends if copy&.on?)

  def asked = latest.first&.answer

  def last_json = copy&.last_sent

  # Whether visitors get JSON, by the tunnels' own word.
  def json? = sides.any? { _1.actual == :on && _1.sent }

  def turn_off? = copy&.on? || sides.any? { _1.actual != :off }

  # Every hostname that shows the page.
  def hostnames = sides.select { _1.actual == :on }.flat_map(&:hostnames).uniq.sort

  # Those that still show the app while it is on elsewhere.
  def left_out = sides.select { _1.actual == :off && _1.hostnames.any? }

  def since = copy&.changed_at

  def by = copy&.changed_by_label

  # The run its line links to.
  def run = (failing || latest.first)&.run

  # The switch that didn't work, which the line is about.
  def failing = latest.find { %w[tunnel_down unknown].include?(_1.outcome) } || latest.find(&:failed?)

  def down = sides.find { _1.actual == :down }

  # The tunnel's own work that a queued switch waits for.
  def waits_for
    parked = latest.find { _1.run.parked? }
    return [ Maintenance.rename_in_way(parked)&.renamed_from || parked.tunnel, "rename" ] if parked

    latest.select { _1.run.queued? }.filter_map { |switch| @board.busy(side_of(switch).tunnel)&.then { [ switch.tunnel, _1 ] } }.first
  end

  # Whether the tunnels say it is on, when they and the console differ.
  def there? = sides.any? { _1.actual == :on }

  private

  def copy = @board.copy(name)

  def copied?(tunnel) = copy&.on? && copy.tunnels.include?(tunnel.instance.id)

  def side_of(switch) = sides.find { _1.switch.equal?(switch) }

  # The switches of the latest press.
  def latest
    @latest ||= begin
      all = sides.filter_map(&:switch).sort_by { -_1.run.id }
      all.select { _1.press == all.first.press }
    end
  end

  def find_state
    return latest.any?(&:change?) ? :changing : :"turning_#{turn}" if latest.any?(&:under_way?)

    actual = sides.map(&:actual)
    return :tunnel_down if actual.include?(:down)
    return :unknown if actual.include?(:unknown)
    return :silent if actual.include?(:silent)
    return :off_failed if actual.include?(:on) && turn == "off" && latest.any?(&:failed?)

    settled_state(actual)
  end

  def settled_state(actual)
    return copy&.on? ? on_state : :differ if actual.include?(:on)
    return :differ if copy&.on? && copy.tunnels.any?
    return :on_failed if latest.any?(&:failed?) && turn == "on"

    :off if since && since > SHOWN_FOR.ago && !copy.on?
  end

  # What each tunnel sends must be what the console has, too.
  def on_state
    return :partly if left_out.any?
    return :other if sides.any? { _1.actual == :on && _1.sent != answer&.digest }

    latest.any? { _1.change? && _1.failed? && _1.run.finished_at > SHOWN_FOR.ago } ? :change_failed : :on
  end

  # How long the page says that it is off again, or that a change of what is sent didn't work.
  SHOWN_FOR = 10.minutes

  # From the later of the tunnel's last read and the last switch there: runs on one tunnel never overlap. What is too long
  # ago to say of it now isn't said, but for an instance that nothing has in maintenance. With what it sends.
  def actual_on(tunnel, switch)
    at, actual, sent = last_known(tunnel, switch)
    actual = :unknown if at && tunnel.old?(at) && (actual != :off || copied?(tunnel))
    [ actual, (sent if actual == :on) ]
  end

  # [ when, what, what it sends ]
  def last_known(tunnel, switch)
    at = tunnel.found_at
    return [ switch.run.finished_at, from_switch(tunnel, switch), switch.outcome == MaintenanceSwitch::SWITCHED ? switch.answer&.digest : switch.sent ] if switch && !switch.under_way? && (at.nil? || at <= switch.run.finished_at)
    return [ at, copied?(tunnel) ? :unknown : :off ] if tunnel.found["file"].nil?

    [ at, from_read(tunnel, tunnel.found), @board.answers_on(tunnel)[name] ]
  end

  def from_switch(tunnel, switch)
    case switch.outcome
    when MaintenanceSwitch::SWITCHED then switch.turn.to_sym
    when MaintenanceSwitch::TUNNEL_DOWN then :down
    when MaintenanceSwitch::UNKNOWN then :unknown
    else switch.before || (copied?(tunnel) ? :on : :off) # as it was
    end
  end

  def from_read(tunnel, found)
    there = @board.names_on(tunnel).include?(name)
    return :off unless there || copied?(tunnel)
    return :down if found["matches"] && found["loaded"] && !found["ready"]
    return :unknown unless self.class.certain?(found)
    return :off unless there

    found["page"] ? :on : :silent
  end
end
