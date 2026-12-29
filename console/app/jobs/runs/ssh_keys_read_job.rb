module Runs
  # Which keys open each of a tenant's instances (SSH-KEYS, Settings, SSH keys), read-only: ansible/ssh_keys.yml, one instance after
  # another. Daily (SshKeysReadsJob), and from the page's Read again. One that can't be read keeps what it had, and why.
  class SshKeysReadJob < RunJob
    include TerraformWork
    include SshKeysReport

    job_type "ssh_keys_read"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    ANSIBLE_TIMEOUT = 10.minutes
    parameter :tenant, :tenant
    limits_concurrency to: 1, key: ->(run_id) { "ssh_keys:#{Run.find(run_id).parameters['tenant']}" }, group: "ssh_keys", duration: 4.hours

    def execute(run, log)
      tenant = run.parameters.fetch("tenant")
      off, on = Instance.current.where(tenant:, in_git: true, in_state: true).order(:name).partition { _1.power_state == "off" }
      off.each { _1.update_columns(ssh_keys_unread: OFF) }
      unread = on.any? ? in_workspace(run) { |workspace| read_all(run, on, log, workspace) } : []
      said = [ ("Read the keys of #{(on - unread).map(&:name).to_sentence}." if (on - unread).any?), ("Couldn't read those of #{(off + unread).map(&:name).to_sentence}." if (off + unread).any?) ].compact.join(" ")
      run.update_columns(summary: said.presence || "The tenant has no instances.")
      raise Runs::Failure.new("check_failed", unread.map(&:ssh_keys_unread).uniq.join("; ")) if on.any? && unread.size == on.size
    end

    private

    # Those it couldn't read.
    def read_all(run, instances, log, workspace)
      run.update_columns(commit_sha: clone(log, workspace))
      deploy = SshKey.deploy_of(run.root)
      console = Integrations::InstanceAccess.current
      removed = removed_keys(workspace, log)
      instances.reject do |instance|
        host = ansible_host(log, workspace, instance.tenant, instance.name)
        found = play!(instance.name, host, log, workspace, failed: "Its keys can't be read: the run's log says why", "ssh_keys_user" => @ssh_user, "ssh_keys_only_read" => true)
        keys = named(found["keys"], console:, deploy:).map { |key| key["kind"] == "personal" && removed.include?(key["fingerprint"]) ? key.merge("removed" => true) : key }
        instance.update_columns(ssh_keys: keys, ssh_keys_read_at: Time.current, ssh_keys_unread: nil)
        SshKey.found!(keys)
      rescue Runs::Failure => e
        log.console("#{instance.name}: #{e.message}")
        instance.update_columns(ssh_keys_unread: e.message.delete_suffix(".").first(300))
        false
      end
    end

    # The fingerprints of the keys that main says were removed: one that is back on an instance is shown as that.
    def removed_keys(workspace, log)
      Generated::RemovedKeysFile.read(workspace.join("repo")).map { _1["fingerprint"] }
    rescue Generated::Refused => e
      log.console(e.message)
      []
    end
  end
end
