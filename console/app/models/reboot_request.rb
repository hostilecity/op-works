# Reboot an instance from its page (INSTANCE-REBOOT, FR-2.5, ADR 0001's exception; mockups instance-reboot*.html): a clean
# restart of its guest, confirmed in a dialog, with no change and no approval. What stops it (stop) is checked for the
# button, when the form is posted, and by the worker before it asks (Runs::RebootJob, with its run as place).
#
# The console's own instance is never rebooted from here: that would stop the worker doing it.
class RebootRequest
  include ActiveModel::Model

  # Why it can't be rebooted now. short and target: the few words in the button's place and where their [link] goes, as
  # Blocked's. message: the dialog's. why: the run's, after "was not rebooted:".
  Stop = Data.define(:message, :short, :target, :why) do
    def initialize(target: nil, **rest) = super
  end

  # What a change does to an instance, and what it is called.
  DOING = { "request" => %w[created creation], "resize" => %w[resized resize], "rebuild" => %w[rebuilt rebuild], "move" => %w[moved move], "rail_move" => %w[moved move], "retire" => %w[retired retire],
            "rename" => %w[renamed rename] }.freeze
  NOUNS = { "services" => "services change", "tidy" => "move", "revert" => "move", "access_control" => "access change", "access_list" => "access change", "tenant" => "tenant change",
            "tenant_root" => "tenant change", "volume_add" => "volume change", "volume_attach" => "volume change", "volume_grow" => "volume change", "volume_delete" => "volume change", "volume_detach" => "volume change" }.freeze

  MOVES_DATA = "data move".freeze

  attr_reader :instance

  # place: the reboot's own run, on the worker.
  def initialize(instance:, place: nil, board: RebootBoard.new(before: place))
    @instance = instance
    @place = place
    @board = board
    super()
  end

  # nil when nothing does. The worker reads the power live, so what was last read doesn't stop it there.
  def stop = stopped_by_instance || stopped_by_change || stopped_by_run || (stopped_by_power unless @place)

  # Takes the reboot's place on its root and starts its run, audited, or returns nil with the reason in errors.
  def submit!(actor:)
    Run.transaction do
      Runs::RootTurn.take([ instance.tenant ])
      @board = RebootBoard.new
      if (reason = stop)
        errors.add(:base, reason.message)
        next nil
      end

      start_run(actor).tap do |run|
        Audit.record(actor:, action: requested, target: instance, changes: { "run" => run.id })
      end
    end
  end

  # Check again: looks once more whether the last restart asked for is back, and asks for none. Returns the run, or nil when
  # none was ever asked for, or a reboot or a look is on its way.
  def check_again!(actor:)
    Run.transaction do
      Runs::RootTurn.take([ instance.tenant ])
      asked = history.asked(instance) or next nil
      run = start_run(actor, look_only: true) or next nil
      history.new(run).note!(**asked.facts.slice(*history::CARRIED).symbolize_keys)
      run
    end
  end

  # What goes down with it, for the dialog, as main's services files and the last read of its runner have it: every
  # hostname on its own tunnel, those other tunnels send to it, and whether a GitHub job runs on it.
  def tunnel_hostnames = @tunnel_hostnames ||= ServicesRequest.route_hostnames(InstanceService.for(instance)&.services.to_h[ServiceCatalog::TUNNEL]).uniq

  def routed_hostnames
    @routed_hostnames ||= InstanceService.where("services ? :tunnel", tunnel: ServiceCatalog::TUNNEL)
      .flat_map { Array(_1.services[ServiceCatalog::TUNNEL].to_h["routes"]) }.select { _1["vm"] == instance.name }.map { _1["hostname"] }.uniq.sort - tunnel_hostnames
  end

  def job_running? = RunnerRead.for(instance)&.busy? || false

  # Whether an earlier restart was asked for and never seen, so it may still come.
  def asked_before? = history.shown(instance)&.unseen? || false

  private

  # What PowerRequest has its own of: the word on the button, whose runs these are, how one starts, and its audit entry.
  def verb = "Reboot"

  def history = Reboot

  def start_run(actor, **extra) = Runs.start_once!("reboot", tenant: instance.tenant, name: instance.name, actor:, **extra)

  def requested = Audit::Actions::INSTANCE_REBOOT_REQUESTED

  def stopped_by_instance
    name = instance.name
    return Stop.new(message: "#{name} is being removed.", short: "Already being removed", why: "it is being removed") unless instance.in_git
    return Stop.new(message: "#{name} isn't created yet.", short: "Not created yet", why: "it isn't created yet") unless instance.in_state
    if (retire = @board.retired?(instance) && InstanceSettings.new(instance:).removal)
      return Stop.new(message: "#{name} is being removed.", short: retire.pending? ? "[Finish the open change] first" : "[Already being removed]", target: retire, why: "it is being removed")
    end
    return Stop.new(message: "#{name} runs this console: #{verb.downcase} it in ESXi.", short: "Runs this console: #{verb.downcase} it in ESXi", why: "it runs this console") if MoveRequest.console_vm?(instance)

    Stop.new(message: "Set up the ESXi host first.", short: "Set up the [ESXi host] first", target: :integrations, why: "the ESXi host isn't set up") unless @board.vsphere?
  end

  # An apply on its root, this instance's or another's, or a move holding it.
  def stopped_by_change
    change = @board.change_on(instance.tenant) or return
    doing, noun = DOING[change.kind] || [ nil, change.moves_data? ? MOVES_DATA : NOUNS.fetch(change.kind, "change") ]
    named = File.basename(change.target_path.to_s).start_with?("instance_") ? change.instance_name : nil
    named = instance.name if named && change.try(:renamed_from) == instance.name # its rename's file has its new name (INSTANCE-RENAME)
    return running(noun, change, of: named) unless doing && named

    running(noun, change, of: named, message: "#{named} is being #{doing}. #{verb} #{named == instance.name ? 'it' : instance.name} when that's done.")
  end

  # Something that writes on it, copies its data, or is a reboot already.
  def stopped_by_run
    if (run = @board.writer_on(instance)) then written_by(run)
    elsif (run = @board.switch_on(instance)) then running("maintenance switch", run)
    elsif (run = @board.copy_on(instance)) then running(RebootBoard::COPIES.fetch(run.job_type), run)
    elsif (run = @board.reboot_on(instance)) then running(run.parameters["look_only"] ? "check" : Reboot.noun(run), run)
    end
  end

  def written_by(run)
    change = @board.change_of(run) if run.job_type == "service_apply"
    running(change&.moves_data? ? MOVES_DATA : RebootBoard::WRITERS.fetch(run.job_type), change || run)
  end

  def running(noun, target, of: nil, message: nil)
    what = of && of != instance.name ? "#{of}'s #{noun}" : "the #{noun}"
    Stop.new(message: message || "#{what.sub(/\Athe /, 'The ')} is still running. #{verb} #{instance.name} when that's done.", short: "#{verb} after [#{what}]", target:, why: "#{what} is running")
  end

  def stopped_by_power
    words = { "off" => "Powered off", "suspended" => "Suspended" }[instance.power_state] or return
    Stop.new(message: "#{instance.name} is #{words.downcase}.", short: "#{words}: can't reboot", why: "it is #{words.downcase}")
  end
end
