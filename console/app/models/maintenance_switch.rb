# One run of a switch (INSTANCE-MAINTENANCE): one instance turned on or off on one tunnel. runs.maintenance: press (the runs
# of one press share it), hostnames (those it was about), before (what visitors got at the press, when that was known),
# began (saved before the play), outcome with why, and settled, what a later read found when the run itself couldn't say.
# gone: the tunnel was removed since, so it says nothing of one installed there later.
#
# Of what visitors get (MAINTENANCE-JSON): answer, the JSON it switches to, as it was at the press, or none for the page;
# change, when it was on already and only that changes; and sent, what was sent before, as MaintenanceStatus::Side has it.
#
# Whatever changes a run and a name's copy locks the run first and the name after it (Maintenance.deciding), as Run#finish! does.
class MaintenanceSwitch
  SWITCHED = "switched".freeze
  # Nothing changed for visitors, each with its own words.
  NOT_SWITCHED = %w[unreachable no_route put_back unreadable too_late origin].freeze
  TUNNEL_DOWN = "tunnel_down".freeze
  UNKNOWN = "unknown".freeze
  TOO_LATE = "too_late".freeze
  # How long a press stands before its run begins, as a reboot's: later, it would switch a site when nobody expects it any more.
  STANDS_FOR = Reboot::STANDS_FOR

  attr_reader :run

  # names: shared by a board of many.
  def initialize(run, names = InstanceNames.new)
    @run = run
    @names = names
  end

  # Ends those still queued past STANDS_FOR (Runs.recover_interrupted!). Returns how many.
  def self.expire!(now: Time.current)
    Run.where(job_type: "maintenance", state: "queued", created_at: ...(now - STANDS_FOR)).order(:id).pluck(:id).count do |id|
      Run.transaction do
        run = Run.lock.find(id)
        next false unless run.queued?

        new(run).expired!(now:)
      end
    end
  end

  def expired?(now: Time.current) = run.created_at < now - STANDS_FOR

  # Nothing was switched, so the console's copy goes back to what it was: off for one that never came on (ended!), and on
  # for one that never went off, as visitors still see the page.
  def expired!(now:)
    note!(outcome: TOO_LATE)
    run.update_columns(summary: words(TOO_LATE))
    RunLog.new(run).console("Not started: it waited longer than #{STANDS_FOR.inspect}. Nothing was switched.")
    run.finish!("failed", reason: "not_switched", actor: Audit::SYSTEM, now:, from: "queued")
  end

  def facts = run.maintenance.to_h

  def note!(**facts) = run.update_columns(maintenance: self.facts.merge(facts.stringify_keys).compact)

  def deciding(&) = run.with_lock { Maintenance.deciding(app, &) }

  # The instance and the tunnel's, as they are called now: either may have been renamed since (INSTANCE-RENAME).
  def app = @app ||= @names.current(run.parameters["app"], since: run.created_at)

  def turn = run.parameters["turn"]

  def tunnel = @tunnel ||= @names.now(run.root, run.parameters["instance"], since: run.created_at)

  def press = facts["press"]

  def hostnames = Array(facts["hostnames"])

  def before = facts["before"]&.to_sym

  def answer = MaintenanceAnswer.load(facts["answer"])

  def change? = facts["change"] == true

  # A digest, nil for the page, or :other.
  def sent = facts["sent"] == "other" ? :other : facts["sent"]

  def under_way? = !run.finished?

  # How it ended, or nil while it goes on. A run that ended without saying (its worker stopped) changed nothing when its play
  # hadn't begun, and otherwise isn't known, until a read settles it.
  def outcome
    return nil if under_way?
    return facts["settled"] == turn ? SWITCHED : "put_back" if facts["settled"]

    facts["outcome"] || (facts["began"] ? UNKNOWN : "put_back")
  end

  # Until a read says so: nothing is taken for granted of a run that didn't say how it ended.
  def unknown? = !under_way? && facts["settled"].nil? && (facts["outcome"].nil? || [ UNKNOWN, TUNNEL_DOWN ].include?(facts["outcome"]))

  def failed? = NOT_SWITCHED.include?(outcome)

  # However its run ended (Run#finish!), a killed worker's and a lost job's too: one that didn't come on isn't on in the
  # console's copy either, or an instance's first route on another tunnel would bring the page along.
  def ended! = (Maintenance.deciding(app) { Maintenance.not_on!(app) } if turn == "on" && failed?)

  # One sentence, as the page, the run and its log say it.
  def words(outcome = self.outcome)
    return change_words(outcome) if change? && [ SWITCHED, *NOT_SWITCHED ].include?(outcome)

    now = turn == "on" ? "Visitors still get the app." : "Visitors still #{sent ? 'get the maintenance JSON' : 'see the maintenance page'}."
    case outcome
    when SWITCHED then turn == "on" ? "#{app} is in maintenance on #{tunnel}'s tunnel." : "#{app} is out of maintenance on #{tunnel}'s tunnel."
    when "unreachable" then "Maintenance didn't turn #{turn}: #{tunnel} can't be reached."
    when "no_route" then turn == "on" ? "Maintenance didn't turn on: its route isn't live yet." : "Maintenance didn't turn off: #{tunnel}'s services must be applied again first."
    when "unreadable" then "Maintenance didn't turn #{turn}: #{tunnel}'s own record of it can't be read. #{now}"
    when "origin" then "Maintenance didn't turn #{turn}. #{facts['why']} #{now}"
    when TOO_LATE then "Maintenance didn't turn #{turn}: it waited too long. #{now}"
    when TUNNEL_DOWN then "#{tunnel}'s tunnel is down, and every site on it."
    when UNKNOWN then "The console can't tell what visitors see now."
    else "Maintenance didn't turn #{turn}. #{now}"
    end
  end

  # What it sends from now on, in a few words.
  def sends = answer ? "JSON with code #{answer.code}" : "the maintenance page"

  # Who turned it, or changed it, once it is so.
  def audit!
    turned = turn == "on" ? Audit::Actions::MAINTENANCE_TURNED_ON : Audit::Actions::MAINTENANCE_TURNED_OFF
    action = change? ? Audit::Actions::MAINTENANCE_CHANGED : turned
    instance = Maintenance.instance_of(app)
    Audit.record(actor: run.starter, action:, target: instance, target_label: (app unless instance), changes: { "tunnel" => tunnel, "hostnames" => hostnames, **({ "sends" => sends, "json" => answer&.body }.compact if turn == "on").to_h, "run" => run.id })
  end

  private

  def change_words(outcome)
    return "Visitors to #{app} get #{sends} now." if outcome == SWITCHED

    why = { "unreachable" => ": #{tunnel} can't be reached", "no_route" => ": its route isn't live yet", "unreadable" => ": #{tunnel}'s own record of it can't be read", TOO_LATE => ": it waited too long" }[outcome]
    "What visitors get didn't change#{why}."
  end
end
