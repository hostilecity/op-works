# Turn maintenance on or off for an instance (INSTANCE-MAINTENANCE, FR-6.8; mockups instance-maintenance*.html): all of its
# hostnames together, on every tunnel that routes to it, each in a run of its own. Confirmed in a dialog, with a second
# factor, no change and no approval. Off is always possible while it is on anywhere, for a retired instance too.
#
# Turning it on says what visitors get (MAINTENANCE-JSON; mockups maintenance-json*.html): the page, or JSON with an HTTP
# code. While it is on, the same form changes that.
class MaintenanceRequest
  include ActiveModel::Model

  Stop = Data.define(:message, :short, :target)

  JSON_CHOICE = "json".freeze

  attr_reader :name, :turn

  # name: the instance's, which may be retired. from: the tunnel's instance whose Routes it was asked on, or nil.
  # sends: what the form was sent with, { choice, code, body }, or nil. change: the form was a Change, so it never turns
  # maintenance on again that was turned off since it was opened.
  def initialize(name:, turn:, from: nil, sends: nil, change: false, board: MaintenanceBoard.new)
    @name = name
    @from = from
    @turn = turn.presence_in(%w[on off])
    @board = board
    @sends = sends
    @change = change
    super()
  end

  # Whether the form has JSON chosen: as it was sent, else what is sent now, or what a switch that failed was to send.
  def json? = @sends ? @sends[:choice] == JSON_CHOICE : current.present?

  # The JSON in the form: as it was typed, else that, else the last one, else one to start from.
  def answer = @answer ||= (MaintenanceAnswer.new(code: @sends[:code], body: @sends[:body]) if @sends && json?) || current || status.last_json || MaintenanceAnswer.load(MaintenanceAnswer::FIRST)

  # Whether it only changes what visitors get.
  def change? = turn == "on" && (@change || status.changes?)

  # Whether a field was sent wrong, which then says so. Turning it off has none.
  def mistyped? = turn == "on" && @sends.present? && json? && (answer.errors.any? || answer.invalid?)

  def status = @board.status(name)

  # Why it can't be switched, or nil. offered?: whether the page says anything at all.
  def stop
    return Stop.new(message: "Choose on or off.", short: nil, target: nil) unless turn
    return Stop.new(message: "#{@from.name}'s tunnel has nothing of #{name} now.", short: nil, target: nil) if @from && !carried?
    return off_stop || access_stop if turn == "off"
    return change_stop if @change && !status.changes?
    return Stop.new(message: "No tunnel of the console's sends a hostname to #{name}.", short: nil, target: nil) unless status.routed? && instance

    console_stop || access_stop
  end

  def submit!(actor:)
    Maintenance.deciding(name) do
      @board = MaintenanceBoard.new
      if (reason = stop)
        errors.add(:base, reason.message)
        next nil
      end

      next nil if mistyped?

      sent = answer if turn == "on" && @sends && json?
      changing = Maintenance.of(name).exists?(on: true)
      if turn == "on"
        Maintenance.wanted!(instance, sent)
        Maintenance.remember!(instance, sent)
      end
      self.class.start!(name, turn, targets, actor:, answer: sent, changing:)
    end
  end

  # One run for each tunnel, or, with no tunnel left to ask, the console's copy alone. In the caller's Maintenance.deciding.
  # answer: the JSON to send. changing: the console has it on already, so where a tunnel has too, only that changes.
  def self.start!(name, turn, sides, actor:, answer: nil, changing: false)
    if sides.empty?
      Maintenance.of(name).where(on: true).find_each { _1.update!(on: false, tunnels: [], answer: nil, changed_by_label: (actor == Audit::SYSTEM ? "system" : actor.email), changed_at: Time.current) }
      return []
    end

    press = SecureRandom.uuid
    sides.map do |side|
      run = Runs.start!(job_type: "maintenance", parameters: { tenant: side.tunnel.instance.tenant, instance: side.name, app: name, turn: }, actor:)
      MaintenanceSwitch.new(run).note!(press:, hostnames: side.hostnames, before: (side.actual unless side.switch&.under_way?), sent: side.sent,
                                       answer: answer&.to_h, change: (true if turn == "on" && changing && side.actual == :on))
      run
    end
  end

  # What it is about, for the dialog.
  def hostnames = targets.flat_map(&:hostnames).uniq.sort

  # The other instances' hostnames on the same tunnels, which drop while cloudflared restarts.
  def others = targets.flat_map { |side| side.tunnel.routes.reject { _1["vm"] == name }.map { _1["hostname"] } }.uniq.sort - hostnames

  def retired? = instance.nil?

  # Its own tunnel stops with it.
  def on_itself? = targets.any? { _1.name == name }

  private

  def current = %i[on_failed partly change_failed].include?(status.state) ? status.asked : status.answer

  def instance = @instance ||= Instance.current.find_by(name:)

  def targets = turn == "on" ? status.sides.select { _1.hostnames.any? } : status.sides

  # Another instance's name is taken only from the page of a tunnel that routes to it, or has it in maintenance.
  def carried?
    tunnel = @board.tunnels.find { _1.instance == @from }
    tunnel && (tunnel.hostnames(name).any? || @board.names_on(tunnel).include?(name))
  end

  def off_stop = (Stop.new(message: "#{name} isn't in maintenance.", short: nil, target: nil) unless status.turn_off?)

  # What a Change was opened on isn't so any more.
  def change_stop
    off = status.state == :turning_off || !Maintenance.of(name).exists?(on: true)
    Stop.new(message: off ? "Maintenance was turned off meanwhile. Nothing was changed." : "Maintenance changed meanwhile. Nothing was changed: look at it again.", short: nil, target: nil)
  end

  # Its page would hide the button that turns it off.
  def console_stop = (Stop.new(message: "#{name} runs this console: no maintenance.", short: "Runs this console: no maintenance", target: nil) if MoveRequest.console_vm?(instance))

  def access_stop = (Stop.new(message: "Set up Instance access first.", short: "Set up [Instance access] first", target: :integrations) unless Integration.for("vm_access").set_up?)
end
