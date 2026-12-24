module Runs
  # A system disk's Grow, before its merge (SYSTEM-DISK-GROW): ansible/system_disk.yml with system_disk_read, which changes
  # nothing on the instance's disk, says what is behind its root filesystem. For the apply job, which opens the VM access
  # credential itself (Runs::VolumeSequence).
  class SystemDiskAnsible < VolumeAnsible
    READS_REPORTS = true

    # What it found, or nil when the instance couldn't be asked.
    def read(log, workspace, tenant, name)
      host = ansible_host(log, workspace, tenant, name)
      playbook(log, workspace, host, {}, check: false, file: "system_disk.yml", extra_vars: { "system_disk_read" => true })
      play_messages(@run, SystemDisk::MARKER).filter_map { SystemDisk.parse(_1) }.last
    end
  end
end
