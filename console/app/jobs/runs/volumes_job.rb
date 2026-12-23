module Runs
  # The volumes step (VOLUME-DISKS, ADR 0017): after an Add or an Attach is applied, ansible/volumes.yml, limited to the
  # instance, finds each of its volumes by SCSI unit, formats one only when it is blank (ext4, label opw-<name>; never
  # a disk with a filesystem or partitions), mounts it by label at /srv/<name> with nofail, and grows a filesystem to
  # its disk. Its volumes come from main's instance file, through the inventory. Started by the apply of an Add or an
  # Attach, or of a request with volumes (owner, 2026-12-21; it waits for the instance and for cloud-init, which mounts
  # them at first boot), and again from the run's Retry. After a Grow that left its instance off (owner, 2026-12-21): by
  # the first plan that sees the instance running again, and from Disks' Grow filesystem; its success clears the Grow's
  # mark.
  class VolumesJob < RunJob
    include AnsibleWork

    job_type "volumes"
    # vsphere: a new instance's run reads its address there (AnsibleWork#reach_vm!), and a rebuild's for its first contact
    # with its new VM (with_rebuilt_host_key).
    NEEDED = %w[github_app vm_access vsphere].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    # A rebuild's (VOLUME-REBUILD): once its volumes are mounted, the run installs its services again.
    parameter :change_request, :change_request, optional: true, state: %w[applied]
    validate_parameters do |values|
      next nil unless values["change_request"]

      change = ChangeRequest.find(values["change_request"])
      { "change_request" => "isn't a rebuild of this instance" } unless change.kind == "rebuild" && change.root == values["tenant"] && InstanceNames.new.now(change.root, change.instance_name, since: change.created_at) == values["instance"]
    end
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    def secrets_for(run) = super.merge("vsphere_password" => @credentials["vsphere"])

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        commit = clone(log, workspace)
        run.update_columns(commit_sha: commit)
        host = ansible_host(log, workspace, tenant, name, by_name: true)
        rebuild = run.parameters["change_request"]&.then { ChangeRequest.find(_1) }
        created = creating_request(tenant, name) unless rebuild
        # But one the inventory has another name for goes by that name, as any other instance.
        reach_vm!(log, host, created, Tenant.by_key(tenant), name, stopped: "its volumes weren't checked") if created && own_name?(host, created)
        recap = with_rebuilt_host_key(rebuild, log, workspace, host, tenant:, name:) { playbook(log, workspace, host, {}, check: false, file: "volumes.yml") }
        unless recap&.finished?
          summary = "#{name}'s volumes aren't all mounted#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}. Read the log, then try again."
          run.update_columns(summary:)
          raise Runs::Failure.new("exit_status", summary)
        end

        filesystems_grown(tenant, name, log)
        summary = "#{name}'s volumes are mounted, from #{commit[0, 7]}: #{recap.changed} tasks changed."
        run.update_columns(summary:)
        log.console(summary)
      end
      services_next(run, log)
    end

    private

    # A rebuild's services, installed again only now that its volumes are mounted and its new SSH host key is trusted
    # (VOLUME-REBUILD). A failure to start the install is only logged: the Services tab's Retry starts it.
    def services_next(run, log)
      change = run.parameters["change_request"]&.then { ChangeRequest.find(_1) }
      return unless change&.services_plan_hash

      # A step of the rebuild's change, beside this one (CHANGE-STEPS).
      steps = Runs::StepRecorder.new(run, apply_run_id: change.apply_run_id)
      steps.follows(:install_services)
      started = Runs.install_services!(change:, actor: Audit::SYSTEM)
      steps.following(:install_services, started, root: change.root)
      log.console("Installing #{change.instance_name}'s services again with Ansible, in a run of its own.")
    rescue StandardError => e
      log.console("Couldn't start the install of #{change.instance_name}'s services (#{e.class.name.demodulize}); Retry on its Services tab starts it.")
    end

    # Every Grow whose filesystem waited (owner, 2026-12-21) for a volume this run mounted: one attached to this instance
    # now, by its path, whatever root the Grow was made in (a tenant move or rename keeps the path). The step grew each
    # filesystem to its disk. A Grow of a volume attached elsewhere since, or no longer, is left (review of #358).
    def filesystems_grown(tenant, name, log)
      paths = Volume.current.where(tenant:, instance_name: name).pluck(:path)
      grown = ChangeRequest.where(kind: "volume_grow", volume_path: paths).where.not(filesystem_ungrown_at: nil).order(:id).to_a
      return if grown.empty?

      ChangeRequest.where(id: grown.map(&:id)).update_all(filesystem_ungrown_at: nil)
      log.console("Filesystem grown on #{grown.map(&:volume_path).uniq.to_sentence}, as a Grow that found its instance off left it: Disks no longer says it isn't.")
    end
  end
end
