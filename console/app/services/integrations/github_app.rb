module Integrations
  # The GitHub App integration (RUNNER-REGISTRATION-SCOPE, GITHUB-APP-REPLACES-TOKEN, ADR 0003 as amended): the
  # console's one GitHub integration, for runner registration and the infrastructure repository's work. Two halves:
  #
  # - What its last passing test, or a read since (Runs::RepositoryReadJob), found (accounts, ready?), read from the integration
  #   row by the web app, which never calls GitHub: the accounts the app is installed on, each with its type and
  #   repositories, for the runner's dropdowns.
  # - The worker's client (new), with the app's private key, which only the worker opens: it signs in as the app (a JWT)
  #   and mints an installation token for each use, narrowed to that use's repository and permissions: Self-hosted
  #   runners for one organization, or Administration for one repository, to mint a runner's registration or removal
  #   token, list the target's runners or delete one; Actions and Metadata, read only, to read jobs; and for the
  #   infrastructure repository alone (repository_token), Contents, read only, to clone it, Contents and Pull requests,
  #   read and write, to push and for its pull requests, Pull requests, read only, to read one, and Actions and
  #   Metadata, read only, for its CI, each revoked once its use is over (revoke). Every failure is Runs::Failure with
  #   GitHub's own short message, never a header or a token.
  class GithubApp
    API = "https://api.github.com".freeze
    KEY = "github_app".freeze
    Account = Data.define(:login, :type, :repositories, :id) do
      def org? = type == "Organization"

      # GitHub's page of the app's installation on the account, where its repositories are chosen: made here, never as an API
      # answered it. nil when what is stored makes none.
      def access_url
        return unless id.to_s.match?(/\A\d+\z/) && login.match?(/\A[A-Za-z0-9-]+\z/)

        "https://github.com/#{"organizations/#{login}/" if org?}settings/installations/#{id}"
      end
    end
    # The permissions each installation needs (Checks::GithubApp), by GitHub's names: the infrastructure repository's
    # (GITHUB-APP-REPLACES-TOKEN), repository runners' and the jobs read; organizations also need Self-hosted runners.
    PERMISSIONS = { "contents" => "write", "pull_requests" => "write", "administration" => "write", "actions" => "read", "metadata" => "read" }.freeze
    ORG_PERMISSIONS = { "organization_self_hosted_runners" => "write" }.freeze
    PERMISSION_LABELS = { "contents" => "Contents", "pull_requests" => "Pull requests", "administration" => "Administration", "actions" => "Actions",
                          "metadata" => "Metadata", "organization_self_hosted_runners" => "Self-hosted runners" }.freeze
    LEVELS = %w[read write admin].freeze
    # The infrastructure repository's uses (GITHUB-APP-REPLACES-TOKEN): a clone or fetch; a push or a pull request's
    # work; a read of a pull request alone; a read of its workflow runs.
    CLONE = { "contents" => "read" }.freeze
    PUSH = { "contents" => "write", "pull_requests" => "write" }.freeze
    PULL_READ = { "pull_requests" => "read" }.freeze
    CI = { "actions" => "read", "metadata" => "read" }.freeze
    PAGES = 10

    def self.integration = Integration.for(KEY)

    # Its last test passed, after the private key now saved was set.
    def self.ready?(integration = self.integration)
      integration.set_up? && integration.last_check_state == "passed" && integration.last_checked_at.present? && integration.last_checked_at >= integration.credential_set_at
    end

    # The accounts the last passing test or a read since found, in login order; [] without one.
    def self.accounts(integration = self.integration)
      return [] unless ready?(integration)

      found = integration.check_results.filter_map { _1["installations"] if _1["ok"] }.first.to_h
      found.map { |login, values| Account.new(login:, type: values.to_h["type"].to_s, repositories: values.to_h["repositories"].to_s.split(",").sort, id: values.to_h["id"]) }.sort_by { _1.login.downcase }
    end

    # When GitHub was asked for them.
    def self.read_at(integration = self.integration)
      Time.zone.parse(integration.check_results.filter_map { _1["read_at"] }.first.to_s) || integration.last_checked_at
    end

    # Keeps a read's installations in place of the last passing test's, which goes on saying whether the app works. Whether
    # it did: not when there is no such test any more, as for a key saved meanwhile.
    # left_out: { login => the permission the app lacks there }, for target_refusal.
    def self.record_installations!(found, left_out: {}, now: Time.current)
      integration.with_lock do
        next false unless ready?(integration)

        integration.update!(check_results: integration.check_results.map { _1.key?("installations") ? _1.merge("installations" => found, "left_out" => left_out, "read_at" => now.utc.iso8601) : _1 })
      end
    end

    # The infrastructure repository, owner/name, as the integration's settings name it.
    def self.repository(integration = self.integration) = integration.settings["repository"].to_s

    def self.account(login, integration = self.integration) = accounts(integration).find { _1.login.casecmp?(login.to_s) }

    # Why target can't be registered, or nil: an account the last test didn't find, an organization's whole for a user
    # account, or a repository the app can't see.
    def self.target_refusal(target, integration = self.integration)
      return "Set up the GitHub integration in Settings, Integrations first." unless ready?(integration)

      account = account(target.account, integration)
      lacks = integration.check_results.filter_map { _1["left_out"] }.first.to_h.find { |login, _| login.casecmp?(target.account) }&.last
      return "The GitHub App has no #{lacks} on #{target.account}: grant it on GitHub, then refresh the list." if lacks
      return "The GitHub App isn't installed on #{target.account}: install it there on GitHub, then refresh the list." unless account
      return "#{account.login} is a user account: register its runners to one repository." if target.org? && !account.org?
      return nil if target.org? || account.repositories.any? { _1.casecmp?(target.name) }

      "The GitHub App can't see #{target.name}: give it access on GitHub, then refresh the list."
    end

    # GitHub's levels compared: write grants read, admin grants write.
    def self.grants?(granted, needed) = LEVELS.index(granted.to_s).to_i >= LEVELS.index(needed.to_s).to_i && LEVELS.include?(granted.to_s)

    # What an installation, as it is stored, lacks of the app's permissions: { permission => level }.
    def self.missing(values)
      granted = values["permissions"].split(",").to_h { _1.split(":", 2) }
      PERMISSIONS.merge(values["type"] == "Organization" ? ORG_PERMISSIONS : {}).reject { |permission, level| grants?(granted[permission], level) }
    end

    # The JWT GitHub accepts for an app: RS256, issued a minute back for clock drift, valid nine minutes.
    def self.jwt(app_id, key, now: Time.current)
      encode = ->(value) { Base64.urlsafe_encode64(value, padding: false) }
      signed = [ { alg: "RS256", typ: "JWT" }, { iat: now.to_i - 60, exp: now.to_i + 540, iss: app_id.to_s } ].map { encode.(_1.to_json) }.join(".")
      "#{signed}.#{encode.(key.sign(OpenSSL::Digest.new('SHA256'), signed))}"
    end

    # The worker's client. settings: the integration's; key: its private key, as the worker opened it. on_token: called
    # with each token minted, before it is used, so the run's log masks it.
    def initialize(settings:, key:, beat: -> { }, on_token: ->(_) { })
      @app_id = settings.fetch("app_id")
      @key = OpenSSL::PKey::RSA.new(key)
      @http = Http.new(beat:)
      @on_token = on_token
    rescue OpenSSL::PKey::PKeyError
      raise Runs::Failure.new("error", "the GitHub App's private key can't be read: save it again in Settings, Integrations")
    end

    # The accounts the app is installed on, each as the test stores it (Checks::GithubApp): its type, the installation's id, its
    # repositories and its permissions. One that is suspended gives no token, so it has no part.
    def installations
      pages("/app/installations", "list the app's installations", jwt: true) { _1.json }.reject { _1["suspended_at"] }.to_h do |installation|
        id = Integer(installation.fetch("id"))
        token = mint(id, { permissions: { "metadata" => "read" } }, installation.dig("account", "login"))
        repositories = begin
          installation_repositories(token)
        ensure
          revoke(token)
        end
        granted = installation["permissions"].to_h.select { |_, level| level.is_a?(String) }
        [ installation.dig("account", "login").to_s, { "type" => installation.dig("account", "type").to_s, "id" => id.to_s, "repositories" => repositories.sort.join(","), "permissions" => granted.sort.map { _1.join(":") }.join(",") } ]
      end
    end

    # A registration or removal token for a runner of target (kind: :registration or :remove), with a token narrowed to
    # what minting it needs.
    def runner_token(target, kind)
      token = installation_token(target, runner_permissions(target))
      response = call(:post, "#{target.api_path}/actions/runners/#{kind == :remove ? 'remove-token' : 'registration-token'}", token:)
      refuse(response, "mint a #{kind == :remove ? 'removal' : 'registration'} token for #{target.name}") unless response.status == 201
      response.json.fetch("token").to_s.tap { @on_token.call(_1) }
    end

    # Deletes the target's runners named in names, as GitHub lists them now; returns the names deleted. One running a
    # job GitHub won't delete (422): it is left, and the others still go.
    def delete_runners(target, names)
      token = installation_token(target, runner_permissions(target))
      found = runners(target, token).select { names.include?(_1["name"]) }
      found.filter_map do |runner|
        response = call(:delete, "#{target.api_path}/actions/runners/#{Integer(runner['id'])}", token:)
        next if response.status == 422

        refuse(response, "delete runner #{runner['name']} from #{target.name}") unless response.status == 204 || response.status == 404
        runner["name"]
      end
    end

    # The repositories whose workflow runs hold target's jobs, and a token that reads them (Actions and Metadata, read):
    # the one repository, or every repository the installation sees in the organization.
    def jobs_access(target)
      permissions = { "actions" => "read", "metadata" => "read" }
      return [ [ target.name ], installation_token(target, permissions) ] unless target.org?

      token = installation_token(target, permissions)
      [ installation_repositories(token).select { _1.split("/").first.casecmp?(target.name) }, token ]
    end

    # An installation token for the infrastructure repository (repository, owner/name) alone, with permissions alone:
    # CLONE, PUSH or CI.
    def repository_token(repository, permissions) = installation_token(RunnerTarget.new(kind: "repo", name: repository), permissions)

    # Revokes an installation token once its use is over. Best effort: one GitHub doesn't revoke expires within the hour.
    def revoke(token)
      call(:delete, "/installation/token", token:)
    rescue Runs::Failure
      nil
    end

    private

    def runner_permissions(target) = target.org? ? { "organization_self_hosted_runners" => "write" } : { "administration" => "write" }

    # An installation token for target's account, narrowed to permissions and, for a repository, to that repository.
    def installation_token(target, permissions)
      found = call(:get, "#{target.api_path}/installation", jwt: true)
      refuse(found, "find the GitHub App's installation on #{target.name}") unless found.ok?
      body = { permissions:, repositories: ([ target.repository_name ] unless target.org?) }.compact
      mint(Integer(found.json.fetch("id")), body, target.name)
    end

    def mint(id, body, name)
      response = call(:post, "/app/installations/#{id}/access_tokens", body:, jwt: true)
      refuse(response, "mint an installation token for #{name}") unless response.status == 201
      response.json.fetch("token").to_s.tap { @on_token.call(_1) }
    end

    def runners(target, token) = pages("#{target.api_path}/actions/runners", "list #{target.name}'s runners", token:) { _1.json["runners"] }

    def installation_repositories(token)
      pages("/installation/repositories", "list the installation's repositories", token:) { _1.json["repositories"] }.filter_map { _1["full_name"].to_s.presence }
    end

    # Every page of a listing, up to PAGES.
    def pages(path, what, **auth)
      (1..PAGES).each_with_object([]) do |page, found|
        response = call(:get, "#{path}?per_page=100&page=#{page}", **auth)
        refuse(response, what) unless response.ok?
        listed = Array(yield(response)).select { _1.is_a?(Hash) }
        found.concat(listed)
        break found if listed.size < 100
      end
    end

    def call(method, path, token: nil, body: nil, jwt: false)
      bearer = @sent = jwt ? self.class.jwt(@app_id, @key) : token
      headers = { "Authorization" => "Bearer #{bearer}", "Accept" => "application/vnd.github+json", "X-GitHub-Api-Version" => "2022-11-28" }
      return @http.public_send(method, "#{API}#{path}", headers:) if %i[get delete].include?(method)

      @http.post("#{API}#{path}", body: (body || {}).to_json, headers: headers.merge("Content-Type" => "application/json"))
    rescue Http::Unreachable => e
      raise Runs::Failure.new("error", "GitHub: #{e.message}")
    end

    def refuse(response, what)
      said = begin
        Said.short(response.json["message"], @sent)
      rescue Http::Unreachable
        nil
      end
      raise Runs::Failure.new("error", "GitHub wouldn't #{what} (HTTP #{response.status}#{": #{said}" if said})")
    end
  end
end
