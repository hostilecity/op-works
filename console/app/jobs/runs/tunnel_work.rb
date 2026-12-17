module Runs
  # Cloudflare Tunnel's changes (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8; owner, 2026-12-17): a services change that also writes
  # or deletes the instance's generated tunnel file (Generated::TunnelFile). Its propose and apply runs are the services
  # change's (service_propose, service_apply), with Terraform beside Ansible:
  #
  # - Before anything is pushed, each hostname the change adds is looked up in Cloudflare with the root's token, read-only:
  #   one that already has a record refuses the change. Nothing is imported or overwritten.
  # - The tunnel's module adds hashicorp/random: the install's commit records it in the root's .terraform.lock.hcl, as
  #   terraform init writes it (ADR 0012), keeping a generated lock file generated.
  # - Its check is the root's Terraform plan, which may change only the tunnel's module, and Ansible's check; one
  #   approval binds both (TunnelPlan).
  # - Its apply runs Terraform, then Ansible: for a Remove, Ansible stops cloudflared first, then Terraform destroys the
  #   tunnel. For the Ansible run that writes the credential, the worker reads the root's sensitive output with the state
  #   bucket's key alone, masks it before anything else is logged, and passes it in the environment only.
  #
  # The root's credentials (vSphere, Cloudflare, the state bucket) are opened only for such a change: a services change of
  # anything else holds none of them.
  module TunnelWork
    RANDOM = 'provider "registry.terraform.io/hashicorp/random"'.freeze
    CLOUDFLARE_API = "https://api.cloudflare.com/client/v4".freeze
    LOCK = ".terraform.lock.hcl".freeze

    # What a tunnel change's approval binds to: its services check (the file's bytes and the ansible/ tree) and the root's
    # Terraform plan, keyed like a plan's fingerprint, and both summaries.
    TunnelPlan = Data.define(:fingerprint, :summary) do
      def self.for(services, terraform, summary: nil)
        fingerprint = OpenSSL::HMAC.hexdigest("SHA256", Runs::TerraformPlan.fingerprint_key, [ services.fingerprint, terraform.fingerprint ].to_json)
        new(fingerprint:, summary: summary || "Terraform: #{terraform.summary} #{services.summary}".strip)
      end

      def power_off? = false
    end

    def secrets_for(run)
      found = super
      return found unless change_request(run).tunnel?

      extra = (TerraformWork::NEEDED - @integrations.keys).index_with { Integration.for(_1) }
      missing = extra.values.reject(&:set_up?).map(&:label)
      raise Runs::Failure.new("error", "#{missing.to_sentence} #{missing.one? ? 'is' : 'are'} not set up in Settings, Integrations: Cloudflare Tunnel's changes run Terraform") if missing.any?

      @integrations.merge!(extra)
      @credentials.merge!(extra.transform_values(&:credential))
      found.merge("vsphere_password" => @credentials["vsphere"], "cloudflare_api_token" => @credentials["cloudflare"])
           .merge(Integrations::Checks::StateBucket.secrets(@credentials["state_bucket"], "state_bucket_key"))
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    private

    # A hostname the change adds that already has a DNS record in Cloudflare refuses it, before anything is pushed: a
    # record in this root's state is never new, so any record found isn't this tunnel's.
    def refuse_existing_records!(change, workspace, log)
      added = Array(change.tunnel_values&.fetch("routes", nil)) - main_hostnames(change, workspace)
      return if added.empty?

      zone_name = change.tunnel_values.fetch("dns_zone")
      zone = Integrations::Cloudflare.zones&.find { _1.name == zone_name }
      raise Runs::Failure.new("refused", "#{zone_name} isn't a zone the Cloudflare token can edit: nothing was pushed") unless zone

      http = Integrations::Http.new(beat: -> { @run.beat! })
      added.each do |hostname|
        response = http.get("#{CLOUDFLARE_API}/zones/#{zone.id}/dns_records?name=#{CGI.escape(hostname)}", headers: { "Authorization" => "Bearer #{@credentials.fetch('cloudflare')}" })
        raise Runs::Failure.new("error", "Cloudflare didn't answer the record lookup for #{hostname} (HTTP #{response.status}): nothing was pushed") unless response.ok?
        if Array(response.json["result"]).any?
          raise Runs::Failure.new("refused", "#{hostname} already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first.")
        end
      end
      log.console("No DNS record in Cloudflare for #{added.to_sentence}.")
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", e.message)
    end

    # The routes' hostnames main's services file has for the instance.
    def main_hostnames(change, workspace)
      file = workspace.join("repo", change.target_path)
      return [] unless file.file? && !file.symlink?

      ServicesRequest.route_hostnames(Generated::ServicesFile.read(file.read, catalog: change.services_catalog)[ServiceCatalog::TUNNEL])
    rescue ServiceCatalog::Invalid
      []
    end

    # The root's lock file with hashicorp/random, which the tunnel's module adds: terraform init (no backend, no
    # credential) records it, and the commit carries it. A lock file the console generated (a new tenant's root) stays
    # generated, with its header over what Terraform wrote. Returns the paths to add to the commit.
    def lock_providers!(change, workspace, log)
      root = root_dir(workspace, change.root)
      lock = root.join(LOCK)
      before = lock.file? && !lock.symlink? ? lock.read : ""
      return [] if before.include?(RANDOM)

      with_plugin_cache { terraform_tool(log).run(%w[terraform init -backend=false -input=false -no-color], env: state_env(workspace).except("GOOGLE_CREDENTIALS"), chdir: root.to_s) }
      after = lock.file? ? lock.read : ""
      raise Runs::Failure.new("error", "terraform init didn't record hashicorp/random in #{Tenants::Roots.path(change.root)}/#{LOCK}") unless after.include?(RANDOM)

      lock.write(Generated::Header.state(before) == :intact ? Generated::Header.wrap(after) : after)
      path = "#{Tenants::Roots.path(change.root)}/#{LOCK}"
      log.console("Recorded hashicorp/random in #{path}, as terraform init locks it (ADR 0012).")
      [ path ]
    end

    # The root's plan for the change, which may change only the tunnel's module (its tunnel and records); anything else
    # on main is applied first, by its own change, and this one made again. Within the module, never a replace or a
    # delete of the tunnel or its secret, which would cut every route and change the credential: only an install creates
    # them, only a Remove deletes them (and nothing else), and a route change creates, updates (a drifted record put
    # back) or deletes its records alone.
    TUNNEL_PARTS = %w[cloudflare_zero_trust_tunnel_cloudflared.this random_bytes.secret].freeze
    RECORD = /\Acloudflare_record\.route\["[^"]+"\]\z/

    def tunnel_terraform(change, log, workspace, lock: false)
      plan = plan_change(log, workspace, change, lock:)
      prefix = "module.tunnel_#{change.instance_name}."
      other = plan.resource_actions.keys.reject { _1.start_with?(prefix) }
      if other.any?
        raise Runs::Failure.new("refused", "the plan also changes #{other.first(3).to_sentence}, outside #{change.instance_name}'s tunnel: apply #{Tenants::Roots.label(change.root)}'s " \
                                           "pending changes first, then make this change again; nothing was changed")
      end

      wrong = plan.resource_actions.reject { |address, actions| tunnel_action?(change, address.delete_prefix(prefix), actions) }
      return plan if wrong.empty?

      raise Runs::Failure.new("refused", "the plan would #{wrong.first(3).map { |address, actions| "#{actions.join(' and ')} #{address}" }.to_sentence}, " \
                                         "which #{change.removes_tunnel? ? 'removing the tunnel' : 'this change'} never does: nothing was changed")
    end

    def tunnel_action?(change, resource, actions)
      return actions == %w[delete] if change.removes_tunnel?
      return [ %w[create], %w[update], %w[delete] ].include?(actions) if RECORD.match?(resource) # an update puts a drifted record back

      TUNNEL_PARTS.include?(resource) && actions == %w[create] && change.tunnel_values&.fetch("install", false) == true
    end

    # Applies the saved plan of the root, holding its lock.
    def apply_tunnel(change, log, workspace)
      Runs::TerraformLock.hold(change.root) { terraform_apply(log, workspace, root_dir(workspace, change.root)) }
      log.console("Applied #{change.instance_name}'s tunnel in #{Tenants::Roots.path(change.root)}.")
    end

    # The tunnel's credential from the root's state, read once its apply has created the tunnel: masked at once, before
    # anything else is logged, and returned for the play's environment only. Never stored or logged.
    def tunnel_credential(change, log, workspace)
      root = root_dir(workspace, change.root)
      out = workspace.join("tunnel-credential")
      terraform_tool(log).run([ "terraform", "output", "-raw", "tunnel_#{change.instance_name}_credential" ], env: state_env(workspace), chdir: root.to_s, stdout_to: out.to_s)
      value = out.read
      out.delete
      wrong = "the root's tunnel_#{change.instance_name}_credential output isn't a tunnel's credentials"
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
  end
end
