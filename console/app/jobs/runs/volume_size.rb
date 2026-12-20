module Runs
  # A volume's size as vSphere has it, never Terraform's state's alone (VOLUME-DISKS part 3; VOLUMES-SPIKE quirk 1): an
  # attached volume's through its instance's VM, an unattached one's with the datastore's browser (Datastore.Browse).
  # A Grow's propose and apply runs refuse a size no more than it.
  module VolumeSize
    private

    def volume_guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })

    def volume_name(change) = File.basename(change.volume_path, ".vmdk")

    # The size vSphere has for the volume now: through its instance's VM when attached, else the datastore's browser.
    def real_volume_gb(change, guest = volume_guest)
      change.attached_volume? ? guest.attached_disk_gb(change.instance_name, change.volume_path) : guest.file_disk_gb(change.volume_path)
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "couldn't read #{change.volume_path}'s size from vSphere (#{e.message.first(200)}): nothing was changed")
    end

    # A Grow, before anything is pushed or applied: the size asked must be more than the size vSphere has.
    def check_volume_size!(change, log)
      return unless change.kind == "volume_grow"

      real = real_volume_gb(change) or raise Runs::Failure.new("refused", "vSphere has no disk at #{change.volume_path}: nothing was changed")
      log.console("vSphere has #{change.volume_path} at #{real} GB.")
      return if change.grown_to > real

      raise Runs::Failure.new("refused", "vSphere has #{change.volume_path} at #{real} GB already: grow it beyond #{real} GB. Nothing was changed")
    end
  end
end
