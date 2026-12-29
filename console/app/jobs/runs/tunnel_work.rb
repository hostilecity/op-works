module Runs
  # Cloudflare Tunnel's changes (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8; owner, 2026-12-17): a services change that also writes
  # or deletes the instance's generated tunnel file (Generated::TunnelFile). Its propose and apply runs are the services
  # change's (service_propose, service_apply), with Terraform beside Ansible:
  #
  # - Before anything is pushed, each hostname the change adds is looked up in Cloudflare with the root's token, read-only:
  #   one that points to another tunnel is taken over (Runs::TunnelTakeover), and any other record refuses the change.
  # - The tunnel's module adds hashicorp/random: the install's commit records it in the root's .terraform.lock.hcl, as
  #   terraform init writes it (ADR 0012), keeping a generated lock file generated.
  # - Its check is the root's Terraform plan, which may change only the tunnel's module, and Ansible's check; one
  #   approval binds both (TunnelPlan).
  # - A takeover's apply is the other way round: Ansible first, so the hostname is served here before its record moves.
  # - Its apply runs Terraform, then Ansible: for a Remove, Ansible stops cloudflared first, then Terraform destroys the
  #   tunnel. The Ansible run gets the tunnel's credential as every services apply on the instance does
  #   (Runs::TunnelCredential), once Terraform has created it.
  #
  # The root's credentials (vSphere, Cloudflare, the state bucket) are opened only for such a change. A services change
  # of anything else on an instance with the tunnel opens the state bucket's key, to read its credential, and Cloudflare's token, to look at sign-ins (Runs::SignInFirst); on any
  # other instance, none of them.
  module TunnelWork
    include CloudflareRecords
    include TunnelTakeover

    RANDOM = 'provider "registry.terraform.io/hashicorp/random"'.freeze
    LOCK = ".terraform.lock.hcl".freeze

    # What a tunnel change's approval binds to: its services check (the file's bytes and the ansible/ tree) and the root's
    # Terraform plan, keyed like a plan's fingerprint, and both summaries.
    TunnelPlan = Data.define(:fingerprint, :whole, :summary) do
      def self.for(services, terraform, summary: nil)
        fingerprint, whole = [ false, true ].map { |all| OpenSSL::HMAC.hexdigest("SHA256", Runs::TerraformPlan.fingerprint_key, [ services.fingerprint, terraform.fingerprint(whole: all) ].to_json) }
        new(fingerprint:, whole:, summary: summary || "Terraform: #{terraform.summary} #{services.summary}".strip)
      end

      def approved_as?(hash) = [ fingerprint, whole ].include?(hash) # as Runs::TerraformPlan's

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

    # The records the change's hostnames have, before anything is written or pushed: a new one with a record of another
    # tunnel's takes it over, with any other record refuses the change (Runs::TunnelTakeover), and one whose route goes
    # keeps its record when that isn't this tunnel's.
    def look_at_records!(change, workspace, log)
      look_at_leaving!(change, nothing: "nothing was pushed", first: true)
      found = new_records(change, workspace, log, nothing: "nothing was pushed", again: "try again")
      take_over!(change, workspace, found, log)
    end

    # Asked again before the merge (Runs::ServiceApplyJob), which may be days later. A record in this root's state is never
    # new, so any found, but those the change takes over, isn't this tunnel's.
    def recheck_new_records!(change, workspace, log)
      nothing = "nothing was merged"
      taken = new_records(change, workspace, log, nothing:, again: "approve it again").keys - change.takes_over.keys
      raise Runs::Failure.new("refused", "#{taken.first} already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first, then approve it again. #{nothing.upcase_first}.") if taken.any?

      refuse_changed_takeovers!(change, nothing:)
      look_at_leaving!(change, nothing:)
    end

    # { a hostname the change adds => its records }, for those that have any.
    def new_records(change, workspace, log, nothing:, again:)
      routes = Array(change.tunnel_values&.fetch("routes", nil))
      return {} if routes.empty?

      added = routes - main_hostnames(change, workspace, nothing:)
      return {} if added.empty?

      found = zoned_records(change, added, nothing:, again:).select { |_, records| records.any? }
      free = added - found.keys
      log.console("No DNS record in Cloudflare for #{free.to_sentence}.") if free.any?
      found
    end

    # The routes' hostnames main's services file has for the instance: none without the file. One that is there and can't
    # be read refuses the change, with Cloudflare not asked: its routes' own records, which are live, would look like
    # someone else's, and the operator would be told to remove them.
    def main_hostnames(change, workspace, nothing:)
      file = workspace.join("repo", change.target_path)
      return [] unless file.exist? || file.symlink?
      raise ServiceCatalog::Invalid, "not a file" unless file.file? && !file.symlink?

      ServicesRequest.route_hostnames(Generated::ServicesFile.read(file.read, catalog: change.services_catalog)[ServiceCatalog::TUNNEL])
    rescue ServiceCatalog::Invalid, Psych::Exception
      raise Runs::Failure.new("refused", "main's services file can't be read, so its routes can't be told: #{nothing}")
    end

    # The root's lock file with hashicorp/random, which the tunnel's module adds: terraform init (no backend, no
    # credential) records it, and the commit carries it. A lock file the console generated (a new tenant's root) stays
    # generated, with its header over what Terraform wrote. Returns the paths to add to the commit.
    def lock_providers!(change, workspace, log)
      root = root_dir(workspace, change.root)
      lock = root.join(LOCK)
      before = lock.file? && !lock.symlink? ? lock.read : ""
      return [] if before.include?(RANDOM)

      begin
        terraform_init(log, root, state_env(workspace).except("GOOGLE_CREDENTIALS"), "-backend=false", locks: true)
      rescue Runs::Failure => e
        raise unless e.reason == "exit_status"

        raise Runs::Failure.new("error", "terraform init couldn't add hashicorp/random to #{Tenants::Roots.path(change.root)}/#{LOCK}: if it couldn't connect, the worker needs outbound rules to " \
                                         "registry.terraform.io and releases.hashicorp.com (443)", exit_status: e.exit_status)
      end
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

    #
    # Nil when a takeover, or a route's removal after one, leaves Terraform nothing to do for the tunnel (settled?): then no
    # plan is applied, so whatever else is left on main can't hold it up.
    def tunnel_terraform(change, log, workspace, lock: false)
      plans = plan_roots(log, workspace, change, lock:, keys: [ change.root ])
      @whole_root = plans.fetch(change.root)
      plans = { change.root => without_sign_in(@whole_root, change) } # which has its own plan (Runs::SignInWork)
      own, other = plans.fetch(change.root).resource_actions.partition { |address, _| own_address?(change, address) }.map(&:to_h)
      settled = settled?(change, own, other)
      tunnel_values!(change, "settled" => settled) if change.tunnel_values && settled != change.tunnel_settled?
      if settled
        log.console("Terraform has nothing to do for #{change.instance_name}'s tunnel: its plan isn't applied.")
        return
      end

      plan = checked_plan(log, change, plans)
      prefix = "module.tunnel_#{change.instance_name}."
      other = other.keys
      if other.any?
        if change.stopped_or_retried_takeover?
          raise Runs::Failure.new("refused", "the plan also changes #{other.first(3).to_sentence}, outside #{change.instance_name}'s tunnel, and nothing else can be applied before this has finished: " \
                                             "remove the route first, then add it again once the rest is applied. Nothing was changed")
        end
        raise Runs::Failure.new("refused", "the plan also changes #{other.first(3).to_sentence}, outside #{change.instance_name}'s tunnel: #{put_back_first(change)}; nothing was changed",
                                plan_again: true, put_back: (change.root unless change.merged?))
      end

      wrong = plan.resource_actions.reject { |address, actions| tunnel_action?(change, address.delete_prefix(prefix), actions) }
      return plan if wrong.empty?

      raise Runs::Failure.new("refused", "the plan would #{wrong.first(3).map { |address, actions| "#{actions.join(' and ')} #{address}" }.to_sentence}, " \
                                         "which #{change.removes_tunnel? ? 'removing the tunnel' : 'this change'} never does: nothing was changed")
    end

    def own_address?(change, address) = address.start_with?("module.tunnel_#{change.instance_name}.") || taken_over_here?(change, address)

    # Whether Terraform has nothing to do for these routes: it never had the record of the one removed, or has moved the one
    # taken over by now. A record of the tunnel's own that only drifted is left with the rest, when there is any.
    def settled?(change, own, other)
      return false unless change.leaves_records.any? || (change.takes_over.any? && change.merged?)

      own.empty? || (other.any? && own.all? { |address, actions| Generated::TunnelFile.hostname_at(address).nil? && actions == %w[update] })
    end

    # Before a takeover is merged: with anything else left to apply in the root, it couldn't finish, and until it has, nothing
    # else can be applied either.
    def refuse_leftovers!(change, run, log)
      return if change.merged?

      before_merge(change, run, log) do |workspace|
        other = main_plan(log, workspace, change.root).resource_actions.keys.reject { own_address?(change, _1) }
        next if other.empty?

        refuse_unmerged!(change, "Tenant #{Tenants::Roots.label(change.root)} has other changes to apply first (#{other.first(3).to_sentence}). Nothing was merged")
      end
    end

    # A record this tunnel took over, or takes over or lets go in this change, or one in another zone than the tunnel's: the root's own
    # resource, by its hostname.
    def taken_over_here?(change, address)
      host = Generated::TunnelFile.hostname_at(address) or return false
      change.tunnel_values.to_h.values_at("takeovers", "zones").any? { _1.to_h.key?(host) } || change.leaves_records.key?(host)
    end

    # What may be done to such a record: one taken over is imported and changed in place, never made or deleted, and one
    # left behind is let go, or deleted while it points here.
    def takeover_action?(change, host, actions)
      return actions == (change.leaves_records.dig(host, "kept") ? %w[forget] : %w[delete]) if change.leaves_records.key?(host)

      actions == %w[update] || (actions == %w[create] && !change.takes_over.key?(host)) # a new one in another zone, or one deleted in Cloudflare since
    end

    def tunnel_action?(change, resource, actions)
      host = Generated::TunnelFile.hostname_at(resource) and return takeover_action?(change, host, actions)
      return actions == %w[delete] if change.removes_tunnel?
      return [ %w[create], %w[update], %w[delete] ].include?(actions) if RECORD.match?(resource) # an update puts a drifted record back

      TUNNEL_PARTS.include?(resource) && actions == %w[create] && change.tunnel_values&.fetch("install", false) == true
    end

    # Applies the saved plan of the root, holding its lock.
    def apply_tunnel(change, log, workspace)
      Runs::TerraformLock.hold(change.root) { way_back(change) { terraform_apply(log, workspace, root_dir(workspace, change.root)) } }
      log.console("Applied #{change.instance_name}'s tunnel in #{Tenants::Roots.path(change.root)}.")
    end
  end
end
