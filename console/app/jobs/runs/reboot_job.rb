module Runs
  # Reboots one instance (INSTANCE-REBOOT, FR-2.5; ADR 0001's exception): asks its guest for a clean restart through the
  # vSphere API (RebootGuest, and nothing else: no power off, power on or reset) and waits until it is back. In order:
  #
  # 1. checks that the press still stands (Reboot::STANDS_FOR) and again what the button checked (RebootRequest, with this
  #    run as its place), then reads its power and its guest tools live;
  # 2. looks over SSH, when Instance access is set up, for a backup its own timer started, and reads its boot id, which is
  #    new at every boot. No answer stops nothing: that may be why it is being rebooted;
  # 3. saves when it asks, and the boot id, then asks: saved first, so a run cut off at any point is never taken for one
  #    that asked nothing (Reboot#outcome);
  # 4. waits up to 10 minutes. RebootGuest confirms nothing, so "back" is read from the server itself: its tools run, SSH
  #    answers, and the boot id isn't the one saved, or, with none saved, its uptime is less than the time since it asked;
  # 5. starts a services check, a run of its own, whose result is never the reboot's.
  #
  # look_only (Check again) takes 4 and 5 alone, on what the last reboot that asked had saved. It never restarts anything.
  #
  # Each look is one fixed command over ssh, not a play: one every 5 seconds is how long the instance was away is known.
  class RebootJob < RunJob
    include GuestWork

    job_type "reboot"
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :look_only, :choice, in: [ true ], optional: true
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    def execute(run, log)
      @reboot = Reboot.new(run)
      @log = log
      @name = @reboot.name
      known_key!
      with_key do
        if @reboot.look_only?
          raise_ended(Reboot::NOT_REBOOTED) unless @reboot.asked?
          raise_ended(Reboot::LOST) unless @vsphere
        else
          ready!
          before = look(BACKUPS)
          not_rebooted!("a backup is running on it") if before&.backup
          ask!(before)
        end
        wait(before)
      end
    end

    private

    # Step 1. The console's own instance is among what stops it (RebootRequest#stop).
    def ready!
      not_rebooted!(Reboot::TOO_LATE) if @reboot.expired?
      instance = Instance.current.find_by(tenant: @run.root, name: @name) or not_rebooted!("it isn't in #{Tenants::Roots.label(@run.root)} now")
      stop = RebootRequest.new(instance:, place: @run).stop
      not_rebooted!(stop.why) if stop
      not_rebooted!("the ESXi host's credential can't be opened: test it in Settings") unless @vsphere

      state = guest.power_state(@name) or not_rebooted!("vSphere has no instance of that name")
      not_rebooted!(state == "suspended" ? "it is suspended" : "it is powered off") unless state == "poweredOn"
      not_rebooted!("its VMware Tools isn't running") unless guest.tools_running?(@name)
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      say("vSphere: #{e.message}")
      not_rebooted!("vSphere didn't answer")
    end

    # Step 3. A refusal from the host asked for nothing, so it leaves no asked_at. Any other error may have come after it was
    # asked: it is waited for all the same.
    def ask!(before)
      say("#{no_look}: going on without knowing whether a backup of its own runs.") unless before
      @reboot.note!(asked_at: Time.current.utc.iso8601(6), boot_id: before&.boot_id)
      guest.reboot(@name) ? say("Asked #{@name} to restart.") : not_asked!("vSphere has no instance of that name")
    rescue VsphereGuestinfo::Refused, VsphereGuestinfo::Fault => e
      say("vSphere: #{e.message}")
      not_asked!("vSphere refused it")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      say("vSphere: #{e.message}. The restart may have been asked for: waiting to see.")
    end

    def not_asked!(why)
      @reboot.note!(asked_at: nil, boot_id: nil)
      not_rebooted!(why)
    end

    # Step 4. before: the look before it asked.
    def wait(before)
      deadline = Time.current + Reboot::WAIT
      last = before&.at # the last answer from before the restart, and the first from after it
      first = nil
      loop do
        started = Time.current
        tools = tools?
        answer = look(BOOT)
        if answer && restarted?(answer)
          first ||= answer.at
          @reboot.note!(restarted: true)
        elsif answer then last = answer.at
        end
        return back!(last, first) if tools && first && answer
        # Without a way in, nothing more can be learned once its tools have stopped and run again.
        ending!(tools, answer) if Time.current >= deadline || (tools && stopped? && @access.nil?)

        beat!
        pause([ LOOK_EVERY - (Time.current - started), 0 ].max)
      end
    end

    # Whether its guest tools run, or nil when vSphere doesn't say.
    def tools?
      return nil if @refused

      running = guest.tools_running?(@name)
      if !running && !stopped?
        @reboot.note!(stopped_at: Time.current.utc.iso8601)
        say("#{@name} stopped.")
      end
      running
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      @refused = e.is_a?(VsphereGuestinfo::Refused) # asking again would only lock the account
      say("vSphere: #{e.message}") unless @unread
      @unread = true
      nil
    end

    def stopped? = @reboot.facts.key?("stopped_at")

    def restarted?(answer)
      saved = @reboot.facts["boot_id"]
      saved ? answer.boot_id != saved : answer.uptime < answer.at - @reboot.time("asked_at")
    end

    # That it restarted is said only when its new boot was seen: tools that stop and run again may have been restarted alone.
    def ending!(tools, answer)
      raise_ended(Reboot::STILL_RUNNING) if answer && !restarted?(answer)
      raise_ended(Reboot::LOST) if tools.nil?
      raise_ended(Reboot::NOT_BACK) unless tools

      raise_ended(@reboot.facts["restarted"] ? Reboot::NO_SIGN_IN : Reboot::NOT_KNOWN)
    end

    # Step 5, once that it is back is saved.
    def back!(last, first)
      @reboot.note!(outcome: Reboot::BACK, back_at: Time.current.utc.iso8601, away_seconds: last && (first - last).round)
      @run.update_columns(summary: @reboot.words(Reboot::BACK))
      say(@reboot.words(Reboot::BACK))
      @reboot.note!(checked: true) if check_services
    end

    def not_rebooted!(why) = raise_ended(Reboot::NOT_REBOOTED, why:)

    def raise_ended(outcome, **facts)
      @reboot.note!(outcome:, **facts)
      @run.update_columns(summary: @reboot.words(outcome))
      raise Runs::Failure.new(outcome, @reboot.words(outcome))
    end
  end
end
