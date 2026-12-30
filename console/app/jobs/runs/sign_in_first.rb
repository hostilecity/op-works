module Runs
  # A hostname never comes online before the sign-in that main has for it, whatever became of the change that was to bring both
  # (ONLINE-ONE-CHANGE, ADR 0025): one that was rejected, reverted in part, or that the console forgot with a restored database. So
  # neither a plan that makes or moves a tunnel's record of the hostname is applied, nor a play that has a tunnel serve it, while
  # Cloudflare has no Access application for it.
  #
  # What main protects is read from its own files, and what is in place from Cloudflare, never from what the console remembers of a
  # change. Cloudflare is only asked about hostnames that main has a sign-in for. The change that puts the hostname online is let through
  # for that hostname: it plans the sign-in itself and applies it first (Runs::SignInWork).
  module SignInFirst
    private

    # plans: { root key => its plan }.
    def refuse_unsigned_records!(plans, change)
      plans.each do |key, plan|
        hosts = plan.resource_actions.filter_map { |address, actions| Runs::TerraformPlan.record_hostname(address) if (actions - %w[delete forget]).any? }
        refuse_unsigned!(@root_workspaces.fetch(key), hosts, change) { |tenant| tenant == key } if hosts.any?
      end
    end

    # content: the services file that a play is about to apply.
    def refuse_unsigned_routes!(workspace, content, change = nil)
      services = YAML.safe_load(content.to_s)
      refuse_unsigned!(workspace, ServicesRequest.route_hostnames(services[ServiceCatalog::TUNNEL]), change) { false } if services.is_a?(Hash)
    end

    # The block says whether the sign-in would be made by the very plan that is refused, in no order.
    def refuse_unsigned!(workspace, hostnames, change)
      hostnames -= [ change.online["hostname"] ] if change&.signs_in?
      signed = signed_on_main(workspace).slice(*hostnames)
      return if signed.empty?
      unless cloudflare_opened?
        raise Runs::Failure.new("refused", "main has a sign-in for #{signed.keys.to_sentence}, and the console can't ask Cloudflare whether it is in place: set Cloudflare up in Settings, Integrations, then try again. Nothing was changed", plan_again: true)
      end

      host, (tenant, name) = signed.except(*access_read { cloudflare_access(workspace).app_domains }).first
      return unless host

      raise Runs::Failure.new("refused", "main has a sign-in for #{host} that isn't in place in Cloudflare, so it isn't brought online: #{sign_in_way(host, tenant, name, yield(tenant))}, then try again. Nothing was changed", plan_again: true)
    end

    # Cloudflare's token, for a play: opened, and masked, only once main has a sign-in to ask about.
    def cloudflare_opened?
      return true if @credentials.key?("cloudflare")

      cloudflare = Integration.for("cloudflare")
      return false unless cloudflare.set_up?

      token = cloudflare.credential
      @run_log.add_secret("cloudflare_api_token", token)
      @credentials = @credentials.merge("cloudflare" => token)
      true
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    # Each hostname that main's files protect: { hostname => [tenant, instance] }.
    def signed_on_main(workspace)
      repo = workspace.join("repo")
      repo.glob("tf-config/tenants/*/access_control_*.tf").sort.each_with_object({}) do |file, found|
        match = Generated::AccessControlFile::PATH.match(file.relative_path_from(repo).to_s) or next
        Generated::AccessControlFile.read(file.read).each { found[_1["hostname"]] = [ Tenants::Roots.key_at(match[:root]), match[:name] ] }
      end
    end

    # The change that is to apply it, where there is one; else what does. Putting a root back that has both would make them in no order,
    # so there it is a change of the sign-in, which applies that alone.
    def sign_in_way(host, tenant, name, together)
      open = AccessControl.changes_for(tenant, name).pending.order(:id).first # of any kind: each plans what main has
      return "finish change ##{open.id} first" if open
      return "save #{host}'s policy again on #{name}'s Access Control tab first, which sets it up" if together

      "put #{Tenants::Roots.label(tenant)} back as it should be first"
    end
  end
end
