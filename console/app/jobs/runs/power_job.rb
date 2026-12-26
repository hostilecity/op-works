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
  # With change_request it ends that change (Runs::ApplyJob#left_off), whose apply found the instance off and turned it on: it
  # waits for the guest to be up first, and marks nothing, so an instance that wasn't stopped from the console still isn't.
  class PowerJob < RunJob
    include GuestWork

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

    def instance = @instance ||= Instance.current.find_by(tenant: @run.root, name: @name)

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

      stoppable! unless @power.on?
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      say("vSphere: #{e.message}")
      not_done!("vSphere didn't answer")
    end

    # A change's own run goes on whatever has started since; the console's own instance is never stopped.
    def stopped_by
      return ("it runs this console" if MoveRequest.console_vm?(instance)) if @power.change?

      PowerRequest.new(instance:, turn: @power.turn, place: @run).stop&.why
    end

    def stoppable!
      up = @power.change? ? waited_for_tools? : guest.tools_running?(@name)
      not_done!("its VMware Tools isn't running, so it can't be asked to shut down") unless up
      before = look(BACKUPS)
      not_done!("a backup is running on it") if before&.backup
      say("#{no_look}: going on without knowing whether a backup of its own runs.") unless before
    end

    # The change's apply has only just turned it on.
    def waited_for_tools?
      deadline = Time.current + Power::WAIT
      until (up = guest.tools_running?(@name)) || Time.current >= deadline
        beat!
        pause(LOOK_EVERY)
      end
      up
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
