module Runs
  # Reboots one instance (INSTANCE-REBOOT, FR-2.5; ADR 0001's exception): asks its guest for a clean restart through the
  # vSphere API (RebootGuest, and nothing else: no power off, power on or reset) and waits until it is back. In order:
  #
  # 1. checks that the press still stands (Reboot::STANDS_FOR) and again what the button checked (RebootRequest, with this
  #    run as its place), then reads its power and its guest
  #    tools live;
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
    job_type "reboot"
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :look_only, :choice, in: [ true ], optional: true
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    LOOK_EVERY = 5.seconds
    BOOT = "cat /proc/sys/kernel/random/boot_id /proc/uptime".freeze
    # As ansible/backup_now.yml looks for one: a oneshot unit is "activating" while it runs.
    BACKUPS = "#{BOOT}; systemctl show --property=ActiveState --value op-works-backup.service op-works-backup-full.service op-works-backup-diff.service".freeze
    BOOT_ID = /\A\h{8}(?:-\h{4}){3}-\h{12}\z/
    UPTIME = /\A(\d+(?:\.\d+)?) \d/

    # at: just before it was asked. uptime in seconds.
    Look = Data.define(:at, :boot_id, :uptime, :backup)

    # What is set up and can be opened; the rest is said when it is needed.
    def secrets_for(_run)
      @vsphere = opened("vsphere")
      @access = opened("vm_access")
      { "vsphere_password" => @vsphere&.last }.compact.merge(@access ? Integrations::Checks::VmAccess.secrets(@access.last, "vm_access_key") : {})
    end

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

    # [settings, credential], or nil.
    def opened(provider)
      integration = Integration.for(provider)
      [ integration.settings, integration.credential ] if integration.set_up?
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      (@unopened ||= []) << provider
      nil
    end

    def guest = @guest ||= VsphereGuestinfo.new(settings: @vsphere.first, password: @vsphere.last, beat: -> { beat! })

    def beat! = @run.beat! || raise(Runs::Ended)

    # The same rule as every Ansible run's (AnsibleWork#pin_renamed!): no look while the instance's pinned key isn't under
    # its new DNS name yet, which would pin whatever answers there, and after a rename only the pinned one is taken.
    def known_key!
      host = @access && Instance.current.find_by(tenant: @run.root, name: @name)&.dns_name or return
      rename = ChangeRequest.latest_dns_rename(@run.root, @name, host) or return
      return @pinned_only = true if rename.host_key_settled?

      @access = nil
      @unfinished = rename
    end

    # Step 1. The console's own instance is among what stops it (RebootRequest#stop).
    def ready!
      not_rebooted!(Reboot::TOO_LATE) if @reboot.expired?
      instance = Instance.current.find_by(tenant: @run.root, name: @name) or not_rebooted!("it isn't in #{Tenants::Roots.label(@run.root)} now")
      stop = RebootRequest.new(instance:, place: @run).stop
      not_rebooted!(stop.why) if stop
      not_rebooted!("the vSphere credential can't be opened: test it in Settings") unless @vsphere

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

    # Why it wasn't looked at over SSH before the restart.
    def no_look
      return "No answer over SSH" if @access
      return "Its DNS name is being changed (change ##{@unfinished.id}), so the console doesn't sign in to it" if @unfinished

      Array(@unopened).include?("vm_access") ? "The Instance access key can't be opened by this worker (test it in Settings, Integrations)" : "Instance access isn't set up"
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
      check_services
    end

    def check_services
      if InstanceService.find_by(tenant: @run.root, name: @name)&.any?
        Runs.check_services!(tenant: @run.root, name: @name, actor: Audit::SYSTEM)
        say("Its services are checked next, in a run of its own.")
      end
      @reboot.note!(checked: true)
    rescue StandardError => e
      say("Couldn't start the check of its services (#{e.class.name.demodulize}): Check now on its Services tab does.")
    end

    def not_rebooted!(why) = raise_ended(Reboot::NOT_REBOOTED, why:)

    def raise_ended(outcome, **facts)
      @reboot.note!(outcome:, **facts)
      @run.update_columns(summary: @reboot.words(outcome))
      raise Runs::Failure.new(outcome, @reboot.words(outcome))
    end

    # One look over SSH, or nil when it wasn't answered: Instance access not set up, no DNS name, no answer, no sign-in.
    def look(script)
      host = @access && Instance.current.find_by(tenant: @run.root, name: @name)&.dns_name
      return nil unless host && AnsibleWork::HOST_NAME.match?(host)

      out = File.join(@dir, "look")
      at = Time.current
      command(@log, timeout: 20.seconds).run([ *ssh, host, script ], chdir: @dir, allow_failure: true, stdout_to: out, quiet: true)
      read(at, File.read(out).scrub.lines(chomp: true))
    rescue Runs::Failure => e
      raise if e.reason == "interrupted" # the worker is stopping

      nil # it took too long
    end

    def read(at, lines)
      boot_id, uptime, *units = lines
      return nil unless BOOT_ID.match?(boot_id.to_s) && UPTIME.match?(uptime.to_s)

      Look.new(at:, boot_id:, uptime: uptime.to_f, backup: units.intersect?(%w[active activating]))
    end

    # The connection as Ansible's (AnsibleWork): the same user, key and pinned host keys, under the inventory's name. A
    # connection of its own each time: a kept one would outlive the restart.
    def ssh
      known = AnsibleWork::KNOWN_HOSTS.()
      FileUtils.mkdir_p(known.dirname, mode: 0o700)
      options = { "UserKnownHostsFile" => known, "StrictHostKeyChecking" => (@pinned_only ? "yes" : "accept-new"), "IdentitiesOnly" => "yes", "BatchMode" => "yes", "ControlPath" => "none",
                  "ConnectTimeout" => 3, "ServerAliveInterval" => 2, "ServerAliveCountMax" => 2 }
      [ "ssh", "-F", "/dev/null", "-T", "-p", "22", "-i", File.join(@dir, "key"), "-l", @access.first.fetch("user"), *options.flat_map { |name, value| [ "-o", "#{name}=#{value}" ] }, "--" ]
    end

    def with_key
      Dir.mktmpdir("reboot") do |dir|
        @dir = dir
        File.write(File.join(dir, "key"), @access.last, perm: 0o600) if @access
        yield
      end
    end

    def say(text) = @log.console(text)

    def pause(seconds) = sleep(seconds)
  end
end
