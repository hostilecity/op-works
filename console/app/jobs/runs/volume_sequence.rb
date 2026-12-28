module Runs
  # What a volume's Grow and Delete do around their apply (VOLUME-DISKS part 3, ADR 0017; owner, 2026-12-20). Neither
  # Terraform nor ESXi powers an instance off or on for a grow, and ESXi locks a running instance's disk (VOLUMES-SPIKE,
  # #142), so for a Grow of a volume the plan shows attached to a running instance, the worker:
  #
  #   1. records on the change that it is powering the instance off (volume_powered_off_at), asks its guest to shut down
  #      cleanly and waits until it is powered off;
  #   2. applies, which grows the disk file;
  #   3. powers the instance on, whether or not the apply succeeded (or the run was ended meanwhile), confirms it is on
  #      and clears the record, and fails loudly, saying the instance is off, if it can't;
  #   4. waits for its guest tools, so its guest has booted;
  #   5. confirms the size vSphere reports now is the size asked;
  #
  # then the volumes step grows the filesystem online, in a run of its own (Runs::ApplyJob#mount_volumes). An instance
  # that was off already stays off: only what the run powered off is powered on. Once the shutdown was asked, every way
  # the sequence stops powers the instance on again if it is off, or leaves the record, saying it may be off, for the
  # change's next run (Runs::VolumeSize#restore_power!). There is no hard power-off: a guest that won't shut down cleanly
  # stops the grow, nothing applied.
  #
  # An unattached volume grows with no downtime, its size confirmed with the datastore's browser. Before either, the
  # size vSphere has is read, never state's alone: a grow to no more than it is refused. A Delete of an attached volume
  # first unmounts it and drops its fstab line (Runs::VolumeAnsible), checking again that no service's input on main is
  # on it; nothing is applied when either fails. That runs before the merge (unmount_before_merge!), so main still
  # declares the volume if it fails, and again before the apply when the change was merged already. Until a Delete of an
  # attached volume can work (VOLUME-DELETE-ATTACHED), it is refused at its form, its approval, its plans and, before its
  # merge, here (ChangeRequest#attached_delete), which one planned before that check may still reach. Only one merged
  # already, whose plan shows the volume on no instance, still unmounts and applies: nothing has the file then.
  module VolumeSequence
    include VolumeSize

    SHUTDOWN_WAIT = 10.minutes
    BOOT_WAIT = 10.minutes
    POLL = 5

    # The VM access credential, for a Delete of an attached volume, which unmounts it first, and a rename, which changes the
    # instance's hostname (Runs::RenameWork). A failure here fails the change too, as ChangeRequestWork's does.
    def secrets_for(run)
      found = super
      change = change_request(run)
      # A system disk's Grow looks at the disk first (Runs::ApplyJob#refuse_stuck_disk!), where the console can log in.
      return found.merge(vm_access_secrets("a Grow looks at the disk first")) if change.grows_system_disk? && Integration.for("vm_access").set_up?
      return found unless (why = instance_access_for(change))

      failing_change(change, from: self.class::CHANGE_STATE) { found.merge(vm_access_secrets(why)) }
    end

    private

    # Why the run signs in to the instance, or nil when it doesn't.
    def instance_access_for(change)
      return "a rename changes the instance's hostname" if change.kind == "rename"
      return "a volume's Detach unmounts it first" if change.detach?

      "a volume's Delete unmounts it first" if change.kind == "volume_delete" && change.attached_volume?
    end

    def vm_access_secrets(why)
      access = Integration.for("vm_access")
      raise Runs::Failure.new("error", "Instance access is not set up in Settings, Integrations: #{why}") unless access.set_up?

      @ssh_user = access.settings.fetch("user")
      @credentials["vm_access"] = access.credential
      Integrations::Checks::VmAccess.secrets(@credentials["vm_access"], "vm_access_key")
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    # A Delete of an attached volume, before its merge: from a clone of main, which still declares it.
    def unmount_before_merge!(change, run, log)
      return unless change.kind == "volume_delete" && change.attached_volume?
      raise Runs::Failure.new("refused", "#{change.attached_delete}: nothing was unmounted, merged or applied") if change.attached_delete

      in_workspace(run) do |workspace|
        clone(log, workspace)
        unmount_volume!(change, run, log, workspace, merged: false)
      end
      steps.start(:delete_disk) # its merge and compare are part of it
      @volume_unmounted = true
    end

    # The merge after a Delete's unmount (the block): when anything stops it before it is merged, a volumes run of its own
    # mounts the volume again from main, which still declares it, and the failure says so.
    def remounting_unmerged(change, log)
      yield
    rescue Runs::Parked
      raise
    rescue StandardError => e
      raise unless @volume_unmounted && !change.reload.merged?

      message = "#{e.is_a?(Runs::Failure) ? masked(e.message) : "the worker hit an error (#{e.class.name.demodulize})"} #{remount!(change, log)}"
      change.update_columns(failure: message.first(1000)) if change.waiting_for_approval? # refused unmerged: it waits again
      raise e.is_a?(Runs::Failure) ? e.exception(message) : Runs::Failure.new("error", message)
    end

    def remount!(change, log)
      Runs.mount_volumes!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM)
      log.console("Mounting #{change.instance_name}'s volumes again with Ansible, in a run of its own.")
      "#{volume_name(change)} on #{change.instance_name} was unmounted for the Delete: a volumes run of its own mounts it again."
    rescue StandardError => e
      "#{volume_name(change)} on #{change.instance_name} was unmounted for the Delete, and its volumes run couldn't start (#{e.class.name.demodulize}): mount it again " \
        "with sudo opw-volume #{volume_name(change)} <unit> on the instance."
    end

    # A Delete merged in this run after its unmount, whose apply waits for a new approval: the volume stays unmounted.
    def unmounted_note(change)
      return "" unless @volume_unmounted && change.kind == "volume_delete"

      ". #{volume_name(change)} on #{change.instance_name} was unmounted for the Delete and stays so: main no longer declares it, and approving the new plan deletes it"
    end

    # Applies (the block) in the change's sequence. plan: the merged commit's, which says what the volume is attached to.
    def volume_apply(change, run, log, workspace, plan, &apply)
      return rebuild_apply(change, log, plan, &apply) if change.kind == "rebuild"
      return apply.call unless ChangeRequest::VOLUME_CHANGE_KINDS.include?(change.kind)

      if change.kind == "volume_delete"
        unmount_volume!(change, run, log, workspace, merged: true) if change.attached_volume? && !@volume_unmounted
        steps.start(:delete_disk)
        return apply.call unless @volume_gone

        log.console("#{change.volume_path} was deleted already: nothing is left to delete.")
        apply.call # so that Terraform's state says so too
        return steps.done(note: :gone_already)
      end

      vm = plan.attached_instance(change.volume_path)
      if vm != (change.instance_name if change.attached_volume?)
        raise Runs::Failure.new("refused", "the plan has #{change.volume_path} #{vm ? "attached to #{vm}" : 'attached to no instance'}, which the change doesn't: nothing was changed")
      end
      return grown_before(change, log, vm, &apply) unless volume_disk(plan, change.volume_path)

      check_volume_size!(change, log, vm:) # one of the Final checks
      steps.start(vm ? :shut_down : :grow_disk)
      return grow_attached(change, log, vm, &apply) if vm

      apply.call
      confirm_size!(change, log, volume_guest, vm: nil)
    end

    # Unmounts the volume and drops its fstab line, from the workspace's clone, after checking its services file again.
    # merged: main no longer declares the volume, so its root's plans are refused until the Delete is applied.
    def unmount_volume!(change, run, log, workspace, merged:)
      name = volume_name(change)
      refuse_in_use!(change, workspace.join("repo"), merged:)
      steps.start(:unmount_volume)
      change.touched!
      ansible = Runs::VolumeAnsible.new(run:, credentials: @credentials, ssh_user: @ssh_user)
      recap = ansible.unmount(log, workspace, change.root, change.instance_name, name)
      return log.console("Unmounted #{name} on #{change.instance_name} and dropped its fstab line.") if recap&.finished?

      raise Runs::Failure.new("exit_status", "couldn't unmount #{name} on #{change.instance_name}#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}: " \
                                             "#{unmount_next(merged)}")
    end

    def unmount_next(merged)
      return "nothing was merged or applied. Read the log, then try again" unless merged

      "nothing was applied, but main no longer declares the volume, so its root's plans are refused: revert its pull request on GitHub"
    end

    # A service with a path on the volume in main's services file (the clone's): the Delete stops (owner, 2026-12-19). A
    # path placed on it at install (VOLUME-ROLES), or an input naming /srv/<name> or a path under it (Volume.users).
    def refuse_in_use!(change, repo, merged:)
      path = repo.join(Generated::ServicesFile.path_for(change.root, change.instance_name))
      return unless path.file?

      catalog = ServiceCatalog.new(repo)
      mount = "/srv/#{volume_name(change)}"
      users = Volume.users(Generated::ServicesFile.read(path.read, catalog:), mount, catalog)
      return if users.empty?

      used = "#{Volume.users_sentence(users, mount, catalog)}: it can't be detached while a service uses it"
      raise Runs::Failure.new("refused", used) if change.detach?

      raise Runs::Failure.new("refused", "#{Volume.users_sentence(users, mount, catalog).sub(/ (is|are) on /, ' on main \\1 on ')}: it can't be deleted while a service uses it; " \
                                         "#{unmount_next(merged)}")
    rescue ServiceCatalog::Invalid, Psych::Exception => e
      raise Runs::Failure.new("refused", "#{change.instance_name}'s services file on main doesn't check, so whether a service uses /srv/#{volume_name(change)} isn't known") if change.detach?

      raise Runs::Failure.new("refused", "#{change.instance_name}'s services file on main doesn't check (#{masked(e.message).first(200)}), so whether a service uses " \
                                         "/srv/#{volume_name(change)} isn't known; #{unmount_next(merged)}")
    end

    def grow_attached(change, log, vm, &apply)
      guest = volume_guest
      return grow_off(change, log, guest, vm, &apply) unless shut_down!(change, guest, vm, log)

      steps.start(:grow_disk)
      failure = nil
      begin
        apply.call
      rescue StandardError => e # Runs::Ended too: the instance is powered on again first
        failure = e
        steps.failed
      end
      steps.start(:start_instance)
      begin
        powered_on!(change, guest, vm, log, failure ? "the apply didn't finish (#{(masked(failure.message).presence || failure.class.name.demodulize).first(200)}), and" : "the volume was grown, but")
      rescue Runs::Failure
        # Grown, but left off: its filesystem waits as for an instance that was off (review of #358).
        filesystem_ungrown!(change) unless failure
        raise
      end
      steps.done if failure # on again, which isn't what failed
      raise failure if failure

      booted(guest, vm, log)
      confirm_grown!(change, log, guest, vm)
    end

    # A disk that didn't grow is that step's failure: the instance is on.
    def confirm_grown!(change, log, guest, vm)
      confirm_size!(change, log, guest, vm:)
    rescue Runs::Failure
      steps.done
      steps.undone(:grow_disk)
      raise
    end

    # A rebuild (VOLUME-REBUILD; owner, 2026-12-21): Grow's sequence around the replace. The worker records the VM it
    # replaces (rebuild_identity: its id, MAC address and disks) and the power-off, and shuts the guest down cleanly, so
    # PostgreSQL stops cleanly; Terraform's replace then destroys the old VM and creates and boots the new one. If the
    # apply fails, the VM with the name is powered on again, as Grow does, and one the apply destroyed without creating
    # the new one is said loudly, whether or not it was running. Once the VM with the name isn't the one recorded, its SSH
    # host key is to be trusted by this change's own volumes run alone (host_key_retrust_at, Runs::AnsibleWork), applied
    # or not, so a partial apply is marked too (review of #359).
    #
    # A plan that finishes an earlier apply of it (ChangeRequestWork#finishing_rebuild!: the VM gone, or replaced with its
    # record left) has nothing to shut down: it is applied, and the instance marked for its new key.
    def rebuild_apply(change, log, plan, &apply)
      vm = change.instance_name
      guest = volume_guest
      replace = plan.vm_change("module.#{vm}")
      return finish_rebuild(change, log, guest, vm, &apply) unless replace && replace.dig("change", "actions").include?("delete")

      identity = Runs::TerraformPlan.rebuild_identity(replace)
      change.update_columns(rebuild_identity: identity)
      steps.start(:shut_down)
      off = shut_down!(change, guest, vm, log)
      steps.done(note: :was_off) unless off
      steps.start(:replace_instance)
      log.console("#{vm} was off before the rebuild: the new instance starts once it is created.") unless off
      # From here the old VM is off: its fleet agent no longer reports (Runs::FleetEnrollment#old_machine?).
      change.update_columns(rebuild_identity: identity.merge("recorded_at" => Time.current.utc.iso8601))
      begin
        apply.call
      rescue StandardError => e # Runs::Ended too
        rebuild_failed!(change, guest, vm, log, e, off)
        raise e
      end
      change.update_columns(host_key_retrust_at: Time.current)
      rebuilt_running!(change, guest, vm, log)
    end

    # The rest of an earlier apply: the VM created, if it is gone, and its record. The VM with the name is the new one.
    def finish_rebuild(change, log, guest, vm, &apply)
      steps.start(:replace_instance)
      log.console("Finishing #{vm}'s rebuild: an earlier apply of it stopped after its marker was applied.")
      apply.call
      change.update_columns(host_key_retrust_at: Time.current)
      rebuilt_running!(change, guest, vm, log)
    rescue StandardError
      identity_changed!(change, guest, vm, log)
      raise
    end

    # The apply failed: the VM with the name is powered on if this run shut it down (the old one, or a new one Terraform
    # created and didn't boot). One it destroyed without creating the new one has nothing to power on: said loudly, even
    # when it was off before. off: whether this run shut it down.
    def rebuild_failed!(change, guest, vm, log, failure, off)
      why = (masked(failure.message).presence || failure.class.name.demodulize).first(200)
      state = guest.power_state(vm)
      if state.nil?
        change.update_columns(volume_powered_off_at: nil, host_key_retrust_at: Time.current)
        raise Runs::Failure.new("error", "#{vm} is gone: the apply destroyed it and didn't create the new instance (#{why}). Its volumes are kept, detached. " \
                                         "Read this run's log, then Plan again on this change, which creates it")
      end
      identity_changed!(change, guest, vm, log)
      return unless off
      return change.update_columns(volume_powered_off_at: nil) if state == "poweredOn"

      powered_on!(change, guest, vm, log, "the apply didn't finish (#{why}), and")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      change.update_columns(host_key_retrust_at: Time.current) # which VM it is now can't be read: only the rebuild's own run may trust a key
      raise Runs::Failure.new("error", "#{vm} may be powered off: the apply didn't finish (#{why}), and its power state can't be read (#{masked(e.message).first(200)}). " \
                                       "Power it on in ESXi's host client now")
    end

    # Marks the change for its new host key when the VM with the name isn't the one it recorded before the apply.
    def identity_changed!(change, guest, vm, log)
      now = guest.vm_id(vm)
      return if now.present? && now == change.rebuild_identity.to_h["id"]

      change.update_columns(host_key_retrust_at: Time.current)
      log.console("#{vm} isn't the instance it was before this apply: its new SSH host key is trusted only by this rebuild's own volumes run.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable
      change.update_columns(host_key_retrust_at: Time.current)
    end

    # Applied: Terraform created and powered on the new VM. It is confirmed on, powered on if not, and waited for.
    def rebuilt_running!(change, guest, vm, log)
      state = begin
        guest.power_state(vm)
      rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
        return log.console("#{vm} was rebuilt, but its power state couldn't be read (#{masked(e.message).first(200)}): look at it in ESXi's host client.")
      end
      if state == "poweredOn"
        change.update_columns(volume_powered_off_at: nil)
      else
        powered_on!(change, guest, vm, log, "the rebuild was applied, but it is off and")
      end
      booted(guest, vm, log)
    end

    # A Grow that left its instance off, whether it was off already or the worker couldn't power it on again: its
    # filesystem grows once it runs (owner, 2026-12-21). Disks says so, with Grow filesystem, and the first plan that
    # sees the instance running starts the volumes step (Runs::PlanJob#grow_filesystems).
    def filesystem_ungrown!(change) = change.update_columns(filesystem_ungrown_at: Time.current, filesystem_auto_started_at: nil)

    # An instance that was off already: grown, and left off.
    def grow_off(change, log, guest, vm, &apply)
      steps.done(note: :was_off)
      steps.start(:grow_disk)
      apply.call
      confirm_size!(change, log, guest, vm:)
      @volume_left_off = vm
      log.console("#{vm} was off before the grow and stays off.")
    end

    # A Grow whose disk the plan leaves alone, as vSphere has it at the size asked already (refuse_volume_plan!): an
    # earlier run grew it, so it is applied as it is, and the volumes step grows the filesystem if its instance is on.
    def grown_before(change, log, vm, &apply)
      steps.start(:grow_disk)
      log.console("vSphere has #{change.volume_path} at #{change.grown_to} GB already: an earlier run grew it.")
      apply.call
      steps.done(note: :grown_already)
      @volume_left_off = vm if vm && volume_guest.power_state(vm) != "poweredOn"
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable
      @volume_left_off = vm
    end

    # Shuts the instance down for the grow. Returns false, doing nothing, when it is off already.
    def shut_down!(change, guest, vm, log)
      state = power_state!(guest, vm)
      return false if state == "poweredOff"
      raise Runs::Failure.new("refused", "#{vm} is #{state}: power it on in ESXi first. Nothing was applied") unless state == "poweredOn"
      # The Disks screen refuses this already; the worker checks too, as a shutdown would stop the worker itself.
      raise Runs::Failure.new("refused", "#{vm} runs the console: the #{power_purpose(change)} would power it off mid-apply. Nothing was applied") if console_vm?(change, vm)

      change.touched!
      change.update_columns(volume_powered_off_at: Time.current)
      log.console("Shutting #{vm}'s guest down for the #{power_purpose(change)}.")
      begin
        guest.shutdown_guest(vm)
        off = wait_until(SHUTDOWN_WAIT) { guest.power_state(vm) == "poweredOff" }
      rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
        shutdown_failed!(change, guest, vm, log, "asking it to shut down failed (#{masked(e.message).first(200)})")
      end
      shutdown_failed!(change, guest, vm, log, "it didn't shut down within #{SHUTDOWN_WAIT.inspect}") unless off
      log.console("#{vm} is powered off.")
      true
    end

    def power_state!(guest, vm)
      guest.power_state(vm) or raise Runs::Failure.new("refused", "vSphere has no VM called #{vm}: nothing was applied")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "couldn't read #{vm}'s power state (#{masked(e.message).first(200)}): nothing was applied")
    end

    def console_vm?(change, vm) = MoveRequest.console_named?(change.root, vm)

    # The shutdown was asked, but the instance isn't known to be off: on again if it is off now, else the change keeps
    # its record, so its next run powers it on if the guest goes down after all.
    def shutdown_failed!(change, guest, vm, log, why)
      state = guest.power_state(vm)
      if state == "poweredOff"
        powered_on!(change, guest, vm, log, "nothing was applied, and")
        raise Runs::Failure.new("error", "#{vm}'s guest went down, but #{why}: it was powered on again, and nothing was applied")
      end
      raise Runs::Failure.new("error", "#{vm}: #{why}. Nothing was applied, and #{vm} may still power off, as its guest was asked to shut down. Look at it in " \
                                       "ESXi's host client; this change's next run powers it on if it is off")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{vm}: #{why}, and its power state can't be read (#{masked(e.message).first(200)}). Nothing was applied, and #{vm} may be powered " \
                                       "off: power it on in ESXi's host client if it is; this change's next run does if it can")
    end

    # Always after the apply, whatever it did: an instance left off is said loudly, and the change keeps its record.
    # outcome: what happened before, as the message says it.
    def powered_on!(change, guest, vm, log, outcome)
      guest.power_on(vm) or raise VsphereGuestinfo::Error, "no VM called #{vm}"
      state = guest.power_state(vm)
      raise VsphereGuestinfo::Error, "it is #{state || 'gone'} after the power-on" unless state == "poweredOn"

      change.update_columns(volume_powered_off_at: nil)
      log.console("Powered #{vm} on.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{vm} is powered off: #{outcome} powering it on failed (#{masked(e.message).first(200)}). Power it on in ESXi's host client now")
    end

    # The grow is applied and the instance is on: a guest slow to boot is said, not a failure; the volumes step that
    # follows has Retry.
    def booted(guest, vm, log)
      return log.console("#{vm} has booted.") if wait_until(BOOT_WAIT) { guest.tools_running?(vm) }

      log.console("#{vm} was powered on, but its guest tools didn't start within #{BOOT_WAIT.inspect}: look at its console in ESXi's host client. " \
                  "If the volumes step fails meanwhile, Retry it once #{vm} is up.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      log.console("#{vm} was powered on, but whether it booted couldn't be read (#{masked(e.message).first(200)}).")
    end

    # After the apply: the size vSphere reports is the size asked, never state's word for it (VOLUMES-SPIKE quirk 1).
    def confirm_size!(change, log, guest, vm:)
      real = begin
        vm ? guest.attached_disk_gb(vm, change.volume_path) : guest.file_disk_gb(change.volume_path)
      rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
        return log.console("The apply finished, but #{change.volume_path}'s size couldn't be read from vSphere afterwards (#{masked(e.message).first(200)}): " \
                           "Disks shows it after the next plan.")
      end
      return log.console("vSphere has #{change.volume_path} at #{real} GB now.") if real == change.grown_to

      raise Runs::Failure.new("error", "the apply finished, but vSphere has #{change.volume_path} at #{real.inspect} GB, not #{change.grown_to} GB: Terraform's state " \
                                       "now records #{change.grown_to} GB, which the disk hasn't. Grow it beyond #{change.grown_to} GB to set it right")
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
