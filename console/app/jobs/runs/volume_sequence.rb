module Runs
  # What a volume's Grow and Delete do around their apply (VOLUME-DISKS part 3, ADR 0017; owner, 2026-12-20). Neither
  # Terraform nor ESXi powers an instance off or on for a grow, and ESXi locks a running instance's disk (VOLUMES-SPIKE,
  # #142), so for an attached volume's Grow the worker:
  #
  #   1. shuts the guest down cleanly and waits until it is powered off;
  #   2. applies, which grows the disk file;
  #   3. powers the instance on, whether or not the apply succeeded, and fails loudly, saying the instance is off, if it
  #      can't;
  #   4. waits for its guest tools, so its guest has booted;
  #   5. confirms the size vSphere reports now is the size asked;
  #
  # then the volumes step grows the filesystem online, in a run of its own (Runs::ApplyJob#mount_volumes). An unattached
  # volume grows with no downtime, its size confirmed with the datastore's browser. Before either, the size vSphere has
  # is read, never state's alone: a grow to no more than it is refused. A Delete of an attached volume first unmounts it
  # and drops its fstab line (Runs::VolumeAnsible), and applies nothing when that fails.
  module VolumeSequence
    include VolumeSize

    SHUTDOWN_WAIT = 10.minutes
    BOOT_WAIT = 10.minutes
    POLL = 5

    # The VM access credential, for a Delete of an attached volume, which unmounts it first. A failure here fails the
    # change too, as ChangeRequestWork's does.
    def secrets_for(run)
      found = super
      change = change_request(run)
      return found unless change.kind == "volume_delete" && change.attached_volume?

      failing_change(change, from: self.class::CHANGE_STATE) { found.merge(vm_access_secrets) }
    end

    private

    def vm_access_secrets
      access = Integration.for("vm_access")
      raise Runs::Failure.new("error", "Instance access is not set up in Settings, Integrations: a volume's Delete unmounts it first") unless access.set_up?

      @ssh_user = access.settings.fetch("user")
      @credentials["vm_access"] = access.credential
      Integrations::Checks::VmAccess.secrets(@credentials["vm_access"], "vm_access_key")
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    # Applies (the block) in the change's sequence.
    def volume_apply(change, run, log, workspace, &apply)
      return apply.call unless ChangeRequest::VOLUME_CHANGE_KINDS.include?(change.kind)

      check_volume_size!(change, log)
      if change.kind == "volume_delete"
        unmount_volume!(change, run, log, workspace) if change.attached_volume?
        return apply.call
      end
      return grow_attached(change, log, &apply) if change.attached_volume?

      apply.call
      confirm_size!(change, log, volume_guest)
    end

    def unmount_volume!(change, run, log, workspace)
      ansible = Runs::VolumeAnsible.new(run:, credentials: @credentials, ssh_user: @ssh_user)
      recap = ansible.unmount(log, workspace, change.root, change.instance_name, volume_name(change))
      return log.console("Unmounted #{volume_name(change)} on #{change.instance_name} and dropped its fstab line.") if recap&.finished?

      raise Runs::Failure.new("exit_status", "couldn't unmount #{volume_name(change)} on #{change.instance_name}" \
                                             "#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}: nothing was applied. Read the log, then Plan again")
    end

    def grow_attached(change, log, &apply)
      guest = volume_guest
      vm = change.instance_name
      shut_down!(guest, vm, log)
      failure = nil
      begin
        apply.call
      rescue StandardError => e
        failure = e
      end
      powered_on!(guest, vm, log, failure)
      raise failure if failure

      booted!(guest, vm, log)
      confirm_size!(change, log, guest)
    end

    def shut_down!(guest, vm, log)
      state = guest.power_state(vm) or raise Runs::Failure.new("refused", "vSphere has no VM called #{vm}: nothing was applied")
      return log.console("#{vm} is off already.") if state == "poweredOff"
      raise Runs::Failure.new("refused", "#{vm} is #{state}: power it on or off first. Nothing was applied") unless state == "poweredOn"

      log.console("Shutting #{vm}'s guest down for the grow.")
      guest.shutdown_guest(vm)
      wait_until(SHUTDOWN_WAIT) { guest.power_state(vm) == "poweredOff" } or
        raise Runs::Failure.new("error", "#{vm} didn't shut down within #{SHUTDOWN_WAIT.inspect}: nothing was applied. Look at it in ESXi's host client")
      log.console("#{vm} is powered off.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "couldn't shut #{vm} down (#{e.message.first(200)}): nothing was applied")
    end

    # Always after the apply, whatever it did: an instance left off is said loudly.
    def powered_on!(guest, vm, log, failure)
      guest.power_on(vm) or raise VsphereGuestinfo::Error, "no VM called #{vm}"
      log.console("Powered #{vm} on.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      applied = failure ? "the apply failed (#{failure.message.first(200)}), and" : "the volume was grown, but"
      raise Runs::Failure.new("error", "#{vm} is powered off: #{applied} powering it on failed (#{e.message.first(200)}). Power it on in ESXi's host client now")
    end

    def booted!(guest, vm, log)
      wait_until(BOOT_WAIT) { guest.tools_running?(vm) } or
        raise Runs::Failure.new("error", "#{vm} was powered on, but its guest tools didn't start within #{BOOT_WAIT.inspect}: look at its console in ESXi's host client")
      log.console("#{vm} has booted.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{vm} was powered on, but its boot couldn't be read (#{e.message.first(200)})")
    end

    # After the apply: the size vSphere reports is the size asked, never state's word for it (VOLUMES-SPIKE quirk 1).
    def confirm_size!(change, log, guest)
      real = real_volume_gb(change, guest)
      return log.console("vSphere has #{change.volume_path} at #{real} GB now.") if real == change.grown_to

      raise Runs::Failure.new("error", "vSphere has #{change.volume_path} at #{real.inspect} GB after the apply, not #{change.grown_to} GB: Terraform's state may record " \
                                       "a size the disk hasn't. Grow it again beyond #{change.grown_to} GB")
    end

    def wait_until(limit)
      deadline = Time.current + limit
      loop do
        return true if yield
        return false if Time.current > deadline

        @run.beat!
        sleep(POLL)
      end
    end
  end
end
