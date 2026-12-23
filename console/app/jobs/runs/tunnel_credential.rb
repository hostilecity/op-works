module Runs
  # Cloudflare Tunnel's credential for the Ansible runs that apply an instance's services (CLOUDFLARE-TUNNEL-SERVICE,
  # TUNNEL-REBUILD): the services applies, and the install that follows a rebuild, whose new system disk has none. It is
  # a sensitive output of the instance's tenant root, read with the state bucket's key alone, masked before anything else
  # is logged, and passed in the play's environment only.
  #
  # Whether the instance has the tunnel is decided twice, since credentials are opened before the clone: from what the
  # console last recorded of main (tunnel_secrets), then against main's own file (tunnel_env).
  module TunnelCredential
    private

    # The state bucket's key opened, and returned to be masked, when the console recorded the tunnel on the instance;
    # nothing for any other instance, or when the run has opened it already (a tunnel change's, Runs::TunnelWork).
    def tunnel_secrets(tenant, name)
      return {} if @credentials.key?("state_bucket")
      return {} unless InstanceService.find_by(tenant:, name:)&.services.to_h.key?(ServiceCatalog::TUNNEL)

      bucket = Integration.for("state_bucket")
      raise Runs::Failure.new("error", "#{bucket.label} is not set up in Settings, Integrations: #{name}'s Cloudflare Tunnel needs it") unless bucket.set_up?

      @integrations = @integrations.merge("state_bucket" => bucket)
      @credentials = @credentials.merge("state_bucket" => bucket.credential)
      Integrations::Checks::StateBucket.secrets(@credentials["state_bucket"], "state_bucket_key")
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    # The play's environment for the tunnel when main's services file (content) lists it, read before any play runs. Main
    # listing one the console hasn't recorded fails the run: without its credential the play would stop at the tunnel.
    def tunnel_env(log, workspace, tenant, name, content)
      return {} unless tunnel_listed?(content)
      unless @credentials.key?("state_bucket")
        raise Runs::Failure.new("refused", tunnel_unrecorded(tenant, name))
      end

      tunnel_credential(log, workspace, tenant, name)
    end

    # Why the console has no record of a tunnel main lists. A file edited by hand is recorded as edited, with no services,
    # however often it is read again: it must be put right first.
    def tunnel_unrecorded(tenant, name)
      if InstanceService.exists?(tenant:, name:, state: "edited")
        return "#{name}'s services file on main was edited by hand, so the console can't use it: nothing was changed on #{name}. Put the file right first, then press Refresh on its page and try again"
      end

      "main has Cloudflare Tunnel on #{name}, which the console hasn't read yet: nothing was changed on it. Press Refresh on its page, then try again"
    end

    # Its routes, or who is in maintenance on it, may be others now: a look at once (INSTANCE-MAINTENANCE).
    def read_tunnel_next(tenant, name, content)
      Runs.read_tunnel!(tenant:, name:, actor: Audit::SYSTEM) if tunnel_listed?(content)
    end

    def tunnel_listed?(content)
      services = YAML.safe_load(content.to_s)
      services.is_a?(Hash) && services.key?(ServiceCatalog::TUNNEL)
    rescue Psych::Exception
      false
    end

    # The tunnel's credential from the root's state: masked at once, before anything else is logged, and returned for the
    # play's environment only. Never stored or logged. The root is initialised first, as a run that planned nothing has
    # a clone no Terraform has run in (TerraformWork#state_list does the same).
    def tunnel_credential(log, workspace, tenant, name)
      out = workspace.join("tunnel-credential")
      read_credential(log, workspace, root_dir(workspace, tenant), name, out)
      value = out.read
      out.delete
      wrong = "the root's tunnel_#{name}_credential output isn't a tunnel's credentials: nothing was changed on #{name}"
      raise Runs::Failure.new("error", wrong) if value.length < RunLog::Masker::MIN_LENGTH

      log.add_secret("tunnel_credential", value)
      parsed = begin
        JSON.parse(value)
      rescue JSON::ParserError
        nil
      end
      secret = parsed["TunnelSecret"] if parsed.is_a?(Hash)
      raise Runs::Failure.new("error", wrong) unless secret.is_a?(String) && secret.length >= RunLog::Masker::MIN_LENGTH

      log.add_secret("tunnel_secret", secret)
      { "OP_WORKS_TUNNEL_CREDENTIAL" => value }
    ensure
      FileUtils.rm_f(out) if out
    end

    def read_credential(log, workspace, root, name, out)
      env = state_env(workspace)
      tool = terraform_tool(log)
      with_plugin_cache { tool.run(%w[terraform init -input=false -no-color], env:, chdir: root.to_s) }
      tool.run([ "terraform", "output", "-raw", "tunnel_#{name}_credential" ], env:, chdir: root.to_s, stdout_to: out.to_s)
    rescue Runs::Failure => e
      raise Runs::Failure.new(e.reason, "#{name}'s Cloudflare Tunnel credential couldn't be read from Terraform's state (#{e.message}): nothing was changed on #{name}", exit_status: e.exit_status)
    end
  end
end
