module Runs
  # A volume's size as vSphere has it, never Terraform's state's alone (VOLUME-DISKS part 3; VOLUMES-SPIKE quirk 1): an
  # attached volume's through its instance's VM, an unattached one's with the datastore's browser (Datastore.Browse).
  # A Grow's propose and apply runs refuse a size no more than it.
  #
  # And an instance the worker powered off for a Grow that didn't finish (change.volume_powered_off_at: a run ended, or
  # the worker stopped, mid-sequence): the change's next propose or apply run powers it on first (restore_power!), and
  # fails loudly when it can't.
  module VolumeSize
    include VolumeFolders

    private

    # Signs in to vSphere with the integration's credential. Its beat never raises: a sequence that powered an instance
    # off powers it on again even when its run was ended meanwhile (Runs::VolumeSequence).
    def volume_guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! })

    def volume_name(change) = File.basename(change.volume_path, ".vmdk")

    # The size vSphere has for the volume now: through the VM it is attached to (vm), else the datastore's browser.
    def real_volume_gb(change, guest = volume_guest, vm: (change.instance_name if change.attached_volume?))
      vm ? guest.attached_disk_gb(vm, change.volume_path) : guest.file_disk_gb(change.volume_path)
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "couldn't read #{change.volume_path}'s size from vSphere (#{masked(e.message).first(200)}): nothing was changed")
    end

    # Whether the datastore has the volume's file.
    def volume_file?(path)
      volume_guest.file?(path)
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "couldn't look for #{path} on the datastore (#{masked(e.message).first(200)}): nothing was changed", plan_again: true)
    end

    # A Grow, before anything is pushed or applied: the size asked must be more than the size vSphere has.
    def check_volume_size!(change, log, vm: (change.instance_name if change.attached_volume?))
      return unless change.kind == "volume_grow"

      real = real_volume_gb(change, vm:) or raise Runs::Failure.new("refused", "vSphere has no disk at #{change.volume_path}: nothing was changed")
      log.console("vSphere has #{change.volume_path} at #{real} GB.")
      return if change.grown_to > real

      raise Runs::Failure.new("refused", "vSphere has #{change.volume_path} at #{real} GB already: grow it beyond #{real} GB. Nothing was changed")
    end

    def power_purpose(change) = change.power_purpose

    # How long after the worker powered an instance off it still powers it on unasked: its shutdown wait, the apply,
    # and the power-on task's wait, with a margin. Later, the instance may have been powered on and off by hand since.
    POWER_RESTORE_WITHIN = 1.hour

    # The instance an earlier run of the change powered off and didn't power on again: on, before anything else, while
    # that was recent; otherwise the operator says it is as they want it, on the change's page (power_checked).
    def restore_power!(change, log)
      return unless (off_at = change.volume_powered_off_at)

      vm = change.instance_name
      if off_at < Time.current - POWER_RESTORE_WITHIN
        raise Runs::Failure.new("refused", "the worker powered #{vm} off for this #{power_purpose(change)} at #{off_at.utc.strftime('%Y-%m-%d %H:%M UTC')} and didn't power it on again; that was too " \
                                           "long ago to power it on unasked. Power it on, or leave it off, in ESXi's host client, then confirm its power on this change's page")
      end

      log.console("An earlier run powered #{vm} off for this #{power_purpose(change)} and didn't power it on again.")
      guest = volume_guest
      state = guest.power_state(vm) or raise VsphereGuestinfo::Error, "no VM called #{vm}"
      if state == "poweredOff"
        guest.power_on(vm)
        state = guest.power_state(vm)
        raise VsphereGuestinfo::Error, "it is #{state || 'gone'} after the power-on" unless state == "poweredOn"

        log.console("Powered #{vm} on.")
      else
        log.console("#{vm} is #{state}.")
      end
      change.update_columns(volume_powered_off_at: nil)
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{vm} may be powered off: an earlier run powered it off for this #{power_purpose(change)}, and powering it on failed (#{masked(e.message).first(200)}). " \
                                       "Power it on in ESXi's host client, then try again")
    end
  end
end
