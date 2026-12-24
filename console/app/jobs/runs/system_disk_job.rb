module Runs
  # The system disk's step (SYSTEM-DISK-GROW, FR-2.3; owner, 2026-12-23): after a Grow of an instance's system disk is
  # applied, ansible/system_disk.yml, limited to the instance, grows its partition and its root filesystem online, whatever
  # made the instance. A swap partition in the way becomes a swap file. It restarts nothing, so it runs on the console's own
  # instance too, and run again it changes nothing. Started by the apply, and again from Grow filesystem and Try again.
  class SystemDiskJob < RunJob
    include AnsibleWork

    job_type "system_disk"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    parameter :instance, :name
    # The apply that started it couldn't say that a swap partition moves (the instance was off, say): it stops before that.
    parameter :keep_swap, :choice, in: [ true ], optional: true
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, {}, check: false, file: "system_disk.yml", extra_vars: ({ "system_disk_keep_swap" => true } if run.parameters["keep_swap"]))
        reading = play_messages(run, SystemDisk::MARKER).filter_map { SystemDisk.parse(_1) }.last
        SystemDisk.record!(tenant:, name:, reading:) if reading
        refuse_unreached!(name)
        unless recap&.finished? && reading
          why = play_messages(run, SystemDisk::FAILED).last&.then { JSON.parse(_1.delete_prefix(SystemDisk::FAILED)).to_s.delete_suffix(".").presence }
          raise Runs::Failure.new("exit_status", "#{name}'s filesystem wasn't grown#{": #{why}" if why}.")
        end

        summary = recap.changed.zero? ? "#{name}'s filesystem already used the whole disk." : "#{name}'s filesystem uses the whole disk now."
        run.update_columns(summary:)
        log.console(summary)
      end
      measure(tenant, name, log)
    end

    private

    # So that its use on Disks is of the new size at once.
    def measure(tenant, name, log)
      Runs.check_sizes!(tenant:, name:, actor: Audit::SYSTEM)
    rescue StandardError => e
      log.console("Couldn't start the measuring of #{name}'s disks (#{e.class.name.demodulize}): the daily check does it.")
    end
  end
end
