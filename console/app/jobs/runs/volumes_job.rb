module Runs
  # The volumes step (VOLUME-DISKS, ADR 0017): after an Add or an Attach is applied, ansible/volumes.yml, limited to the
  # instance, finds each of its volumes by SCSI unit, formats one only when it is blank (ext4, label opw-<name>; never
  # a disk with a filesystem or partitions), mounts it by label at /srv/<name> with nofail, and grows a filesystem to
  # its disk. Its volumes come from main's instance file, through the inventory. Started by the apply of an Add or an
  # Attach, or of a request with volumes (owner, 2026-12-21; it waits for the instance and for cloud-init, which mounts
  # them at first boot), and again from the run's Retry.
  class VolumesJob < RunJob
    include AnsibleWork

    job_type "volumes"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        commit = clone(log, workspace)
        run.update_columns(commit_sha: commit)
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, {}, check: false, file: "volumes.yml")
        unless recap&.finished?
          summary = "#{name}'s volumes aren't all mounted#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}. Read the log, then Retry."
          run.update_columns(summary:)
          raise Runs::Failure.new("exit_status", summary)
        end

        summary = "#{name}'s volumes are mounted, from #{commit[0, 7]}: #{recap.changed} tasks changed."
        run.update_columns(summary:)
        log.console(summary)
      end
    end
  end
end
