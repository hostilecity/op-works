module Runs
  # Stops or starts one instance (INSTANCE-POWER, FR-2.5; ADR 0001's exception), as Runs::RebootJob restarts one: a stop asks
  # its guest to shut down (ShutdownGuest), a start turns it on (PowerOnVM_Task). Its power is never cut: a guest that
  # doesn't shut down stays on, and the run says so. In order:
  #
  # 1. checks that the press still stands and again what the button checked (PowerRequest, with this run as its place), then
  #    reads its power live, and before a stop its guest tools, and over SSH whether a backup of its own runs;
  # 2. saves when it asks, then asks, so a run cut off at any point is never taken for one that asked nothing (Power#outcome).
  #    A stop is recorded on the instance first (Instance#stopped_at): whenever it goes off after that, it was asked to;
  # 3. waits up to 10 minutes: until it is off, or until its guest tools run;
  # 4. after a start, starts a services check and a plan of its tenant, runs of their own.
  #
  # One that is off, or on, already is done. look_only (Check again) takes 3 and 4 alone.
  #
  # With change_request it ends that change (Runs::ApplyJob#left_off), whose apply found the instance off and turned it on.
  # Nobody is there to press again, so it waits, parked between two looks (Runs::Parked), for what would refuse a press and ends
  # by itself: work on the instance, its guest starting, and a backup, also one that was due while it was off and starts
  # in the first minutes. It marks nothing, so an instance that wasn't stopped from the console still isn't.
  class PowerJob < RunJob
    include GuestWork

    WORK_EVERY = 30.seconds

    job_type "power"
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :turn, :choice, in: %w[on off]
    parameter :look_only, :choice, in: [ true ], optional: true
    parameter :change_request, :change_request, state: ChangeRequest::STATES, optional: true
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    def execute(run, log)
      @power = Power.new(run)
      @log = log
      @name = @power.name
      known_key!
      with_key do
        if @power.look_only?
          raise_ended(@power.not_done) unless @power.asked?
          raise_ended(Power::NOT_KNOWN) unless @vsphere
        else
          return done! if ready! == :already

          ask!
        end
        @power.on? ? wait_on : wait_off
      end
    end

    private

    def instance = @instance ||= row

    # One that ends a change goes by its name, which no other current instance has: undoing a move leaves it in the other tenant.
    def row = @power.change? ? Instance.current.find_by(name: @name) : super

    # Step 1. :already when it is as asked.
    def ready!
      not_done!(Power::TOO_LATE) if @power.expired?
      instance or not_done!("it isn't in #{Tenants::Roots.label(@run.root)} now")
      why = stopped_by
      not_done!(why) if why
      not_done!("the ESXi host's credential can't be opened: test it in Settings") unless @vsphere

      state = guest.power_state(@name) or not_done!("vSphere has no instance of that name")
      not_done!("it is suspended") if state == "suspended"
      return :already if (state == "poweredOn") == @power.on?

      if @power.change? then work_done!
      elsif !@power.on? then stoppable!
      end
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      say("vSphere: #{e.message}")
      wait_for("vSphere to answer", Power::WAIT) if @power.change? && !e.is_a?(VsphereGuestinfo::Refused)
      not_done!("vSphere didn't answer")
    end

    # A change's own run goes on whatever has started since; the console's own instance is never stopped.
    def stopped_by
      return ("it runs this console" if MoveRequest.console_vm?(instance)) if @power.change?

      PowerRequest.new(instance:, turn: @power.turn, place: @run).stop&.why
    end

    def stoppable!
      not_done!(NO_TOOLS) unless guest.tools_running?(@name)
      before = look(BACKUPS)
      not_done!("a backup is running on it") if before&.backup
      say("#{no_look}: going on without knowing whether a backup of its own runs.") unless before
    end

    NO_TOOLS = "its VMware Tools isn't running, so it can't be asked to shut down".freeze

    # The same for one that ends a change, whose apply has only just turned it on: what ends by itself is waited for.
    def work_done!
      if (run = RebootBoard.new.busy_on(instance, change: @run.parameters["change_request"]))
        what = RebootBoard.work(run)
        wait_for("#{what} to end", Power::WAIT_FOR_WORK)
        not_done!("#{what} was still running after #{Power::WAIT_FOR_WORK.inspect}")
      end
      unless guest.tools_running?(@name)
        wait_for("its guest to start", Power::WAIT)
        not_done!(NO_TOOLS)
      end
      seen = look(BACKUPS)
      wait_for("it to answer over SSH", Power::WAIT) if seen.nil? && @access
      return say("#{no_look}: going on without knowing whether a backup of its own runs.") unless seen

      if seen.backup
        wait_for("its backup to finish", Power::WAIT_FOR_WORK)
        not_done!("a backup was still running on it after #{Power::WAIT_FOR_WORK.inspect}")
      end
      wait_for("a backup that may start now that it is on", Power::WAIT) if seen.uptime < Power::SETTLED && backs_up?
    end

    def backs_up? = InstanceService.for(instance)&.services.to_h.key?("backup_agent")

    # Parks the run until the next look, or returns once it has waited for this for as long as limit.
    def wait_for(what, limit)
      waits = @power.facts["waits"].to_h
      since = waits[what]&.then { Time.iso8601(_1) } || Time.current
      return if Time.current >= since + limit

      unless waits.key?(what)
        @power.note!(waits: waits.merge(what => since.utc.iso8601))
        said = "Waiting for #{what}."
        @run.update_columns(summary: said)
        say(said)
      end
      raise Runs::Parked, WORK_EVERY
    end

    # Step 2. A refusal from the host asked for nothing. Any other error may have come after it was asked.
    def ask!
      @power.note!(asked_at: Time.current.utc.iso8601(6))
      mark_stopped unless @power.on? || @power.change?
      asked = @power.on? ? guest.power_on(@name) : guest.shutdown_guest(@name)
      asked ? say("Asked #{@name} to #{@power.on? ? 'start' : 'shut down'}.") : not_asked!("vSphere has no instance of that name")
    rescue VsphereGuestinfo::Refused, VsphereGuestinfo::Fault => e
      say("vSphere: #{e.message}")
      not_asked!("vSphere refused it")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      say("vSphere: #{e.message}. It may have been asked: waiting to see.")
    end

    def mark_stopped = instance.update_columns(stopped_at: Time.current, stopped_by_label: @run.started_by_label)

    def not_asked!(why)
      @power.note!(asked_at: nil)
      instance.update_columns(Instance::NOT_STOPPED) unless @power.on? || @power.change?
      not_done!(why)
    end

    # Step 3.
    def wait_off
      waiting do |deadline|
        state = said { guest.power_state(@name) }
        return done! if state == "poweredOff"

        raise_ended(state ? Power::STILL_ON : Power::NOT_KNOWN) if deadline
      end
    end

    def wait_on
      waiting do |deadline|
        return done! if said { guest.tools_running?(@name) }
        next unless deadline

        state = said { guest.power_state(@name) }
        seen!("on") if state == "poweredOn"
        raise_ended(state == "poweredOn" ? Power::NOT_UP : Power::NOT_KNOWN)
      end
    end

    def waiting
      deadline = Time.current + Power::WAIT
      loop do
        started = Time.current
        yield started >= deadline
        beat!
        pause([ LOOK_EVERY - (Time.current - started), 0 ].max)
      end
    end

    # What vSphere says, or nil when it doesn't.
    def said
      return nil if @refused

      yield
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      @refused = e.is_a?(VsphereGuestinfo::Refused) # asking again would only lock the account
      say("vSphere: #{e.message}") unless @unread
      @unread = true
      nil
    end

    # As it is now, for the pages, until a plan that started later reads it (Runs::InstanceSync).
    def seen!(state)
      facts = { power_state: state, power_seen_at: Time.current }
      facts.merge!(Instance::NOT_STOPPED) if state == "on"
      instance&.update_columns(facts)
    end

    def done!
      mark_stopped if !@power.on? && !@power.change? && instance && instance.stopped_at.nil?
      seen!(@power.turn)
      @power.note!(outcome: Power::DONE, done_at: Time.current.utc.iso8601)
      @run.update_columns(summary: @power.words(Power::DONE))
      say(@power.words(Power::DONE))
      return unless @power.on?

      check_services
      read_again
      put_keys
    end

    # A deploy key it waited for while it was off, and one that is to go (SSH-KEYS).
    def put_keys
      SshKey.approved_for(@run.root).each { |key| Runs.put_owed_keys!(key) }
      Runs.take_keys_off!(tenant: @run.root, actor: Audit::SYSTEM) if SshKeyRemoval.owed_tenants.include?(@run.root)
    rescue StandardError => e
      say("Couldn't start changing its SSH keys (#{e.class.name.demodulize}): the daily run does.")
    end

    # Its address may be another now, and a volume that grew while it was off has its filesystem to grow (Runs::PlanJob).
    def read_again
      Runs.refresh_plans!(roots: [ @run.root ], actor: Audit::SYSTEM)
    rescue StandardError => e
      say("Couldn't start a plan to read it again (#{e.class.name.demodulize}): the hourly one does.")
    end

    def not_done!(why) = raise_ended(@power.not_done, why:)

    def raise_ended(outcome, **facts)
      @power.note!(outcome:, **facts)
      @run.update_columns(summary: @power.words(outcome))
      raise Runs::Failure.new(outcome, @power.words(outcome))
    end
  end
end
