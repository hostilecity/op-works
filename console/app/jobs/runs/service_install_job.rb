module Runs
  # A requested VM's first install of its services (SERVICES-MARKETPLACE, FR-4.1, FR-4.2; ADR 0009): the services chosen
  # at request are in the request's change, approved with it and merged with it, so once its apply has created the VM
  # the worker installs them, with Ansible from main limited to its host: first_boot.yml waits for SSH and cloud-init,
  # then playbook.yml installs every service its services file names, in the playbook's order (dependencies first). A
  # failure leaves the VM created: its Services tab shows Install failed, with Retry, which runs this again.
  class ServiceInstallJob < RunJob
    include AnsibleWork

    job_type "service_install"
    NEEDED = %w[github vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    # One Ansible run per instance at a time, as the checks and services applies (their key).
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 2.hours

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        commit = clone(log, workspace)
        run.update_columns(commit_sha: commit)
        host = ansible_host(log, workspace, tenant, name)
        env = secret_env(log)
        booted = playbook(log, workspace, host, env, check: false, file: "first_boot.yml")
        raise Runs::Failure.new("exit_status", "#{name} didn't come up for Ansible: #{unfinished(booted)}") unless booted&.finished?

        recap = playbook(log, workspace, host, env, check: false)
        raise Runs::Failure.new("exit_status", "Ansible didn't finish installing #{name}'s services: #{unfinished(recap)}") unless recap&.finished?

        run.update_columns(summary: "Installed: #{recap.changed} tasks changed.")
        log.console("Installed #{name}'s services from #{commit[0, 7]}: #{recap.changed} tasks changed.")
      end
      follow_up(run, log)
    end

    private

    def unfinished(recap) = recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : "no recap in the log"

    # A check then shows the instance in sync. It can't undo the install, so a failure to start it is only logged.
    def follow_up(run, log)
      Runs.check_services!(tenant: run.root, name: run.parameters.fetch("instance"), actor: Audit::SYSTEM)
    rescue StandardError => e
      log.console("Couldn't start the check that follows an install (#{e.class.name.demodulize}); Check now, on the Services tab, starts it.")
    end
  end
end
