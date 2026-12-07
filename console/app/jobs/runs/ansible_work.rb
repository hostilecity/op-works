module Runs
  # What the jobs that run Ansible share (P4-INSTALL, ADR 0009): a clone of the repository (Runs::TerraformWork's git
  # helpers), the VM access integration's key, the service secrets a host's inputs name, and ansible-playbook limited to
  # that host. The key and the secrets reach Ansible only through the environment and a 0600 file in the run's workspace,
  # and are masked in the log.
  #
  # Host keys are trusted on first use and kept in the worker's storage (KNOWN_HOSTS): a key that changes later fails the
  # run. A VM rebuilt from an image gets new ones: its rebuild forgets the old key (VOLUME-REBUILD); until then,
  # ssh-keygen -R <host> -f storage/ssh/known_hosts in the worker clears it (docs/runbooks/console-features.md).
  module AnsibleWork
    extend ActiveSupport::Concern
    include TerraformWork

    ANSIBLE_TIMEOUT = 45.minutes
    KNOWN_HOSTS = -> { Rails.root.join("storage/ssh/known_hosts") }
    RECAP = /\A(?<host>\S+)\s+:\s+ok=(?<ok>\d+)\s+changed=(?<changed>\d+)\s+unreachable=(?<unreachable>\d+)\s+failed=(?<failed>\d+)/
    ENV_LOOKUP = /lookup\('env',\s*'(?<name>[A-Z][A-Z0-9_]{0,62})'\)/

    Recap = Data.define(:ok, :changed, :unreachable, :failed) do
      def finished? = unreachable.zero? && failed.zero?
    end

    def secrets_for(run)
      @network = false
      open_integrations!
      @ssh_user = @integrations.fetch("vm_access").settings.fetch("user")
      { "github_token" => @credentials["github"], "github_header" => @git_auth }
        .merge(Integrations::Checks::VmAccess.secrets(@credentials["vm_access"], "vm_access_key"))
    end

    private

    # The inventory's name for project/name's VM, from the clone's inventory, or Runs::Failure.
    def ansible_host(log, workspace, project, name)
      out = workspace.join("inventory.json")
      ansible(log).run([ "ansible-inventory", "--list" ], env: ansible_env(workspace), chdir: workspace.join("repo/ansible").to_s, stdout_to: out.to_s)
      inventory = JSON.parse(out.read)
      hosts = inventory.dig("_meta", "hostvars").to_h.select { |_, vars| vars["instance_project"] == project && vars["instance_name"] == name }
      raise Runs::Failure.new("refused", "the inventory has no host for #{name} in #{project}") if hosts.empty?

      @hostvars = hosts.values.first
      hosts.keys.first
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "ansible-inventory gave no inventory")
    end

    # The service secrets the host's inputs name, as environment variables, each masked in the log first. Refuses when
    # one isn't set in Settings, Service secrets: Ansible would set an empty password.
    def secret_env(log)
      names = @hostvars.to_json.scan(ENV_LOOKUP).flatten.uniq.sort
      secrets = ServiceSecret.where(name: names).index_by(&:name)
      missing = names - secrets.keys
      raise Runs::Failure.new("refused", "#{missing.join(', ')} #{missing.one? ? 'isn\'t' : 'aren\'t'} set in Settings, Service secrets") if missing.any?

      names.to_h do |name|
        value = secrets.fetch(name).value
        log.add_secret("service_secret_#{name}", value)
        [ name, value ]
      end
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a service secret can't be opened by this worker: set it again in Settings, Service secrets")
    end

    # ansible-playbook for one host: --check --diff changes nothing. Returns the host's recap from the log, or nil when
    # the log has none (cut, or Ansible stopped before it).
    def playbook(log, workspace, host, env, check:)
      argv = [ "ansible-playbook", "playbook.yml", "--limit", host, *(check ? %w[--check --diff] : []) ]
      ansible(log).run(argv, env: ansible_env(workspace).merge(env), chdir: workspace.join("repo/ansible").to_s, allow_failure: true)
      recap(host)
    end

    def recap(host)
      lines = @run.log_lines.where(stream: "out").order(position: :desc).limit(50).pluck(:text)
      found = lines.lazy.filter_map { RECAP.match(_1.strip) }.find { _1[:host] == host }
      found && Recap.new(ok: found[:ok].to_i, changed: found[:changed].to_i, unreachable: found[:unreachable].to_i, failed: found[:failed].to_i)
    end

    def ansible(log) = command(log, timeout: self.class::ANSIBLE_TIMEOUT)

    def ansible_env(workspace)
      ssh = workspace.join("ssh")
      key = ssh.join("key")
      unless key.file?
        FileUtils.mkdir_p(ssh, mode: 0o700)
        key.write(@credentials.fetch("vm_access"))
        key.chmod(0o600)
      end
      known = self.class::KNOWN_HOSTS.()
      FileUtils.mkdir_p(known.dirname, mode: 0o700)
      FileUtils.touch(known)
      base_env(workspace).merge(
        "ANSIBLE_CONFIG" => workspace.join("repo/ansible/ansible.cfg").to_s,
        "ANSIBLE_REMOTE_USER" => @ssh_user,
        "ANSIBLE_PRIVATE_KEY_FILE" => key.to_s,
        "ANSIBLE_HOST_KEY_CHECKING" => "True",
        "ANSIBLE_SSH_ARGS" => "-o UserKnownHostsFile=#{known} -o StrictHostKeyChecking=accept-new -o IdentitiesOnly=yes -o ControlMaster=auto " \
                              "-o ControlPersist=60s -o ControlPath=#{ssh}/cm-%%C",
        "ANSIBLE_LOCAL_TEMP" => workspace.join("ansible-tmp").to_s,
        "ANSIBLE_RETRY_FILES_ENABLED" => "False",
        "ANSIBLE_NOCOLOR" => "1",
        "ANSIBLE_DISPLAY_SKIPPED_HOSTS" => "False",
        "ANSIBLE_DISPLAY_OK_HOSTS" => "False",
        "ANSIBLE_DEPRECATION_WARNINGS" => "False"
      )
    end
  end
end
