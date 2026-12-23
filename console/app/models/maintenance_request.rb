# Turn maintenance on or off for an instance (INSTANCE-MAINTENANCE, FR-6.8; mockups instance-maintenance*.html): all of its
# hostnames together, on every tunnel that routes to it, each in a run of its own. Confirmed in a dialog, with a second
# factor, no change and no approval. Off is always possible while it is on anywhere, for a retired instance too.
class MaintenanceRequest
  include ActiveModel::Model

  Stop = Data.define(:message, :short, :target)

  attr_reader :name, :turn

  # name: the instance's, which may be retired. from: the tunnel's instance whose Routes it was asked on, or nil.
  def initialize(name:, turn:, from: nil, board: MaintenanceBoard.new)
    @name = name
    @from = from
    @turn = turn.presence_in(%w[on off])
    @board = board
    super()
  end

  def status = @board.status(name)

  # Why it can't be switched, or nil. offered?: whether the page says anything at all.
  def stop
    return Stop.new(message: "Choose on or off.", short: nil, target: nil) unless turn
    return Stop.new(message: "#{@from.name}'s tunnel has nothing of #{name} now.", short: nil, target: nil) if @from && !carried?
    return off_stop || access_stop if turn == "off"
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

      Maintenance.wanted!(instance) if turn == "on"
      self.class.start!(name, turn, targets, actor:)
    end
  end

  # One run for each tunnel, or, with no tunnel left to ask, the console's copy alone. In the caller's Maintenance.deciding.
  def self.start!(name, turn, sides, actor:)
    if sides.empty?
      Maintenance.of(name).where(on: true).find_each { _1.update!(on: false, tunnels: [], changed_by_label: (actor == Audit::SYSTEM ? "system" : actor.email), changed_at: Time.current) }
      return []
    end

    press = SecureRandom.uuid
    sides.map do |side|
      run = Runs.start!(job_type: "maintenance", parameters: { tenant: side.tunnel.instance.tenant, instance: side.name, app: name, turn: }, actor:)
      MaintenanceSwitch.new(run).note!(press:, hostnames: side.hostnames, before: (side.actual unless side.switch&.under_way?))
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

  def instance = @instance ||= Instance.current.find_by(name:)

  def targets = turn == "on" ? status.sides.select { _1.hostnames.any? } : status.sides

  # Another instance's name is taken only from the page of a tunnel that routes to it, or has it in maintenance.
  def carried?
    tunnel = @board.tunnels.find { _1.instance == @from }
    tunnel && (tunnel.hostnames(name).any? || @board.names_on(tunnel).include?(name))
  end

  def off_stop = (Stop.new(message: "#{name} isn't in maintenance.", short: nil, target: nil) unless status.turn_off?)

  # Its page would hide the button that turns it off.
  def console_stop = (Stop.new(message: "#{name} runs this console: no maintenance.", short: "Runs this console: no maintenance", target: nil) if MoveRequest.console_vm?(instance))

  def access_stop = (Stop.new(message: "Set up Instance access first.", short: "Set up [Instance access] first", target: :integrations) unless Integration.for("vm_access").set_up?)
end
