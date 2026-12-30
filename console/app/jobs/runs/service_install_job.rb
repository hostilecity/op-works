module Runs
  # A requested VM's first install of its services (SERVICES-MARKETPLACE, FR-4.1, FR-4.2; ADR 0009 amendment): the
  # services chosen at request are in the request's change, approved and merged with it, and its apply recorded what
  # that approval covers (services_plan_hash: the services file and the ansible/ tree at the merge, ServicesPlan). Once
  # the VM is created, the worker installs them with Ansible from main, limited to its host, but only while main's file
  # and tree are the ones approved: otherwise nothing runs, and Check and approve (a check of main as it is, then an
  # approval, SERVICES-CHECK-APPROVE) or another services change installs them.
  # first_boot.yml waits for SSH and cloud-init, then playbook.yml installs every service the file names, dependencies
  # first. A failure leaves the VM created: its Services tab shows Install failed, with Retry, which runs this again.
  # The fleet agent picked at request installs here like any service, with a one-time token the worker gets from
  # fleet-cmdb first (FLEET-AGENT-SERVICE, Runs::FleetEnrollment).
  # A rebuilt instance with Cloudflare Tunnel gets its credential back here, as its new system disk has none
  # (TUNNEL-REBUILD, Runs::TunnelCredential). Its record of which routes it served is gone too: one of main's that it didn't, as the last
  # read found, is looked at, and held back when cloudflared wouldn't take its app (TUNNEL-ORIGIN-CERT, Runs::OriginWork).
  class ServiceInstallJob < RunJob
    include AnsibleWork
    include FleetEnrollment
    include TunnelCredential
    include SignInFirst
    include OriginWork

    job_type "service_install"
    # vsphere: it connects at the address the new VM's guest tools report (AnsibleWork#reach_vm!).
    NEEDED = %w[github_app vm_access vsphere].freeze
    # The fleet agent role's report that it found an agent enrolled already (Runs::FleetEnrollment#drop_unused_host).
    READS_REPORTS = true
    parameter :tenant, :tenant
    parameter :change_request, :change_request, state: %w[applied]
    validate_parameters do |values|
      change = ChangeRequest.find(values["change_request"])
      next { "change_request" => "is for another tenant" } unless change.root == values["tenant"]

      # A rebuild's (VOLUME-REBUILD): main's services file as its apply recorded it.
      next nil if change.kind == "rebuild" && change.services_plan_hash

      { "change_request" => "isn't a request with services" } unless change.kind == "request" && change.services_file
    end
    # One Ansible run per instance at a time, as the checks and services applies (their key).
    limits_concurrency to: 1, key: ->(run_id) { Runs::ServiceProposeJob.ansible_key(run_id) }, duration: 2.hours

    def secrets_for(run)
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      super.merge(fleet_secrets, tunnel_secrets(change.root, change.instance_name), cloudflare_secrets(change.root, change.instance_name), "vsphere_password" => @credentials["vsphere"])
    end

    def execute(run, log)
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      name = change.instance_name
      in_workspace(run) do |workspace|
        commit = clone(log, workspace)
        run.update_columns(commit_sha: commit)
        file = workspace.join("repo", Generated::ServicesFile.path_for(change.root, name))
        content = file.file? ? file.read : ""
        if ServicesPlan.for(content, ansible_tree(log, workspace), nil).fingerprint != change.services_plan_hash
          raise Runs::Failure.new("needs_approval", "#{name}'s services file or Ansible roles on main aren't the ones its request approved: nothing was installed. " \
                                                    "Check and approve, on its Services tab, checks main as it is now and installs them once approved")
        end

        refuse_unsigned_routes!(workspace, content)
        host = ansible_host(log, workspace, change.root, name, by_name: true)
        # At the new VM's own address: the worker's resolver may not know a requested one's name yet, and a rebuilt one's
        # (VOLUME-REBUILD) may still give the old address.
        reach_vm!(log, host, change, Tenant.by_key(change.root), name, stopped: "nothing was installed")
        env = secret_env(log).merge(tunnel_env(log, workspace, change.root, name, content))
        booted = playbook(log, workspace, host, env, check: false, file: "first_boot.yml")
        refuse_unreached!(name)
        raise Runs::Failure.new("exit_status", "#{name} didn't come up for Ansible: #{unfinished(booted)}") unless booted&.finished?

        read = https_routes(content).any? ? routes_read(change.root, name) : {}
        after = run.log_lines.maximum(:position) || 0
        recap = playbook(log, workspace, host, env.merge(fleet_env(log, change.root, name, content, rebuilt: (change if change.kind == "rebuild"))), check: false, extra_vars: (read.merge(HOLD) if read.any?))
        drop_unused_host(run, log, change.root, name)
        refuse_unreached!(name)
        raise Runs::Failure.new("exit_status", "Ansible didn't finish installing #{name}'s services: #{unfinished(recap)}") unless recap&.finished?

        note_held!(change, name, https_routes(content), log, after:)
        read_liveness(log, change.root, name) if listed?(content)
        run.update_columns(summary: "Installed: #{recap.changed} tasks changed.")
        @content = content
        log.console("Installed #{name}'s services from #{commit[0, 7]}: #{recap.changed} tasks changed.")
      end
      follow_up(change, log)
    end

    private

    def unfinished(recap)
      return "no recap in the log" unless recap

      "#{recap.unreachable} unreachable, #{recap.failed} failed#{", exit status #{recap.status}" unless recap.status.zero?}"
    end

    # A check then shows the instance in sync. It can't undo the install, so a failure to start it is only logged.
    def follow_up(change, log)
      Runs.check_services!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM)
      read_tunnel_next(change.root, change.instance_name, @content)
    rescue StandardError => e
      log.console("Couldn't start the check that follows an install (#{e.class.name.demodulize}); Check now, on the Services tab, starts it.")
    end
  end
end
