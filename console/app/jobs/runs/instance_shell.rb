module Runs
  # One fixed command on an instance over ssh, whose output stays in memory (SERVICE-TABS-DOCKER). The connection is
  # Ansible's (AnsibleWork): the same user, key and pinned host keys, under the instance's own name.
  module InstanceShell
    extend ActiveSupport::Concern

    # The Instance access key, when it is set up and can be opened: its use says so otherwise.
    def secrets_for(_run)
      integration = Integration.for("vm_access")
      return {} unless integration.set_up?

      @access = [ integration.settings, integration.credential ]
      Integrations::Checks::VmAccess.secrets(@access.last, "vm_access_key")
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      {}
    end

    private

    # [0, its output], or [why not, nil]: "access" (not set up), "renaming" (HostKeyRule: a change of its DNS
    # name is unfinished, so nothing is sent), "unreached", or "failed" (it answered, the command didn't).
    def shell(tenant, name, argv, timeout:)
      return [ "access", nil ] unless @access

      host = Instance.current.find_by(tenant:, name:)&.dns_name
      return [ "unreached", nil ] unless host && AnsibleWork::HOST_NAME.match?(host)

      rule = HostKeyRule.for(tenant, name, host)
      return [ "renaming", nil ] if rule.unfinished

      out = +"".b
      status = with_key { |dir| command(@run_log, timeout:).run([ *ssh(dir, pinned: rule.pinned), host, argv.shelljoin ], chdir: dir, allow_failure: true, into: out) }
      return [ 0, out.force_encoding(Encoding::UTF_8) ] if status.zero?

      [ status == 255 ? "unreached" : "failed", nil ] # 255: ssh's own, for no answer and no sign-in
    rescue Runs::Failure => e
      raise if e.reason == "interrupted" # the worker is stopping

      [ "unreached", nil ]
    end

    def ssh(dir, pinned:)
      known = AnsibleWork::KNOWN_HOSTS.()
      FileUtils.mkdir_p(known.dirname, mode: 0o700)
      options = { "UserKnownHostsFile" => known, "StrictHostKeyChecking" => HostKeyRule.checking(pinned), "IdentitiesOnly" => "yes", "BatchMode" => "yes", "ControlPath" => "none",
                  "ConnectTimeout" => 5, "ServerAliveInterval" => 5, "ServerAliveCountMax" => 2 }
      [ "ssh", "-F", "/dev/null", "-T", "-p", "22", "-i", File.join(dir, "key"), "-l", @access.first.fetch("user"), *options.flat_map { |option, value| [ "-o", "#{option}=#{value}" ] }, "--" ]
    end

    def with_key
      Dir.mktmpdir("shell") do |dir|
        File.write(File.join(dir, "key"), @access.last, perm: 0o600)
        yield dir
      end
    end
  end
end
