module Runs
  # What a reboot (Runs::RebootJob) and a stop or start (Runs::PowerJob) share: the ESXi host's credential, and Instance
  # access when it is set up; one fixed look over SSH; and the check of its services once it is up. The job sets @run, @log
  # and @name first.
  module GuestWork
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

    # The same rule as every sign-in's (HostKeyRule): no look while the instance's pinned key isn't under
    # its new DNS name yet, which would pin whatever answers there, and after a rename only the pinned one is taken.
    def known_key!
      host = @access && row&.dns_name or return
      rule = HostKeyRule.for(row.tenant, @name, host)
      @pinned_only = rule.pinned
      @unfinished = rule.unfinished
      @access = nil if @unfinished
    end

    # The instance as the console has it now, or nil.
    def row = Instance.current.find_by(tenant: @run.root, name: @name)

    # Why it wasn't looked at over SSH before it was asked.
    def no_look
      return "No answer over SSH" if @access
      return "Its DNS name is being changed (change ##{@unfinished.id}), so the console doesn't sign in to it" if @unfinished

      Array(@unopened).include?("vm_access") ? "The Instance access key can't be opened by this worker (test it in Settings, Integrations)" : "Instance access isn't set up"
    end

    # Whether it was seen to.
    def check_services
      if InstanceService.find_by(tenant: @run.root, name: @name)&.any?
        Runs.check_services!(tenant: @run.root, name: @name, actor: Audit::SYSTEM)
        say("Its services are checked next, in a run of its own.")
      end
      true
    rescue StandardError => e
      say("Couldn't start the check of its services (#{e.class.name.demodulize}): Check now on its Services tab does.")
      false
    end

    # One look over SSH, or nil when it wasn't answered: Instance access not set up, no DNS name, no answer, no sign-in.
    def look(script)
      host = @access && row&.dns_name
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
      options = { "UserKnownHostsFile" => known, "StrictHostKeyChecking" => HostKeyRule.checking(@pinned_only), "IdentitiesOnly" => "yes", "BatchMode" => "yes", "ControlPath" => "none",
                  "ConnectTimeout" => 3, "ServerAliveInterval" => 2, "ServerAliveCountMax" => 2 }
      [ "ssh", "-F", "/dev/null", "-T", "-p", "22", "-i", File.join(@dir, "key"), "-l", @access.first.fetch("user"), *options.flat_map { |name, value| [ "-o", "#{name}=#{value}" ] }, "--" ]
    end

    def with_key
      Dir.mktmpdir("guest") do |dir|
        @dir = dir
        File.write(File.join(dir, "key"), @access.last, perm: 0o600) if @access
        yield
      end
    end

    def say(text) = @log.console(text)

    def pause(seconds) = sleep(seconds)
  end
end
