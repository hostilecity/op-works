module Integrations
  module Checks
    # The GitHub App (RUNNER-REGISTRATION-SCOPE, GITHUB-APP-REPLACES-TOKEN, ADR 0003 as amended): it signs in as the app
    # with a JWT from its private key, lists the app's installations and the repositories each one sees, and checks each
    # installation was granted the app's permissions (GithubApp::PERMISSIONS, and Self-hosted runners for an
    # organization), failing with the one missing named. On the infrastructure repository it mints a token narrowed to it
    # with the permissions the worker's uses need there (Contents and Pull requests, read and write; Actions and Metadata,
    # read), which GitHub refuses for a permission the installation lacks, reads Infra CI's workflow runs with it, as
    # the worker does before a merge, and revokes it. What it found (logins, account types, repositories and permissions, nothing
    # secret) is kept with its result, so the runner's dropdowns list only those, and the web app never calls GitHub.
    # Permissions are checked here only: the install assumes this passed (owner, 2026-12-19).
    class GithubApp < Check
      API = Integrations::GithubApp::API
      PAGES = Integrations::GithubApp::PAGES

      # Each line of the key is masked on its own, as the log may show any of them.
      def self.secrets(credential, name) = VmAccess.secrets(credential, name)

      private

      def checks
        key = begin
          OpenSSL::PKey::RSA.new(@credential)
        rescue OpenSSL::PKey::PKeyError
          stop("The private key can't be read: save the .pem file from the app's settings")
        end
        @jwt = secret("github_app_jwt", Integrations::GithubApp.jwt(@settings["app_id"], key))
        app = get("/app", @jwt)
        stop("GitHub refused the app: check its App ID and private key (#{said(app, 'message')})") unless app.ok?

        installations = paged("/app/installations", @jwt) { Array(_1.json) }
        stop("The app isn't installed on any account: install it from its page on GitHub") if installations.empty?

        found = installations.to_h { [ _1.dig("account", "login").to_s, installation(_1) ] }
        passed("Installed on #{found.map { |login, values| "#{login} (#{pluralize(values['repositories'].split(',').size, 'repository', 'repositories')})" }.to_sentence}",
               "app" => { "slug" => app.json["slug"].to_s }, "installations" => found)
        found.each { |login, values| permissions(login, values) }
        infrastructure(found)
      end

      def installation(installation)
        id = Integer(installation.fetch("id"))
        token = post("/app/installations/#{id}/access_tokens", { permissions: { metadata: "read" } })
        repositories = paged("/installation/repositories", secret("installation_token_#{id}", token)) { Array(_1.json["repositories"]) }.map { _1["full_name"].to_s }
        granted = installation["permissions"].to_h.select { |_, level| level.is_a?(String) }
        { "type" => installation.dig("account", "type").to_s, "id" => id.to_s, "repositories" => repositories.sort.join(","),
          "permissions" => granted.sort.map { _1.join(":") }.join(",") }
      end

      def permissions(login, values)
        granted = values["permissions"].split(",").to_h { _1.split(":", 2) }
        needed = Integrations::GithubApp::PERMISSIONS.merge(values["type"] == "Organization" ? Integrations::GithubApp::ORG_PERMISSIONS : {})
        needed.each do |permission, level|
          next if Integrations::GithubApp.grants?(granted[permission], level)

          failed("Missing #{Integrations::GithubApp::PERMISSION_LABELS.fetch(permission)} (#{level == 'write' ? 'read/write' : 'read'}) on #{login}")
        end
      end

      # The infrastructure repository (GITHUB-APP-REPLACES-TOKEN): an installation must see it, and give a token for it
      # alone with what the worker's uses there need.
      def infrastructure(found)
        repository = @settings["repository"].to_s
        _, values = found.find { |_, installation| installation["repositories"].split(",").any? { _1.casecmp?(repository) } }
        return failed("Not installed on #{repository}") unless values

        permissions = Integrations::GithubApp::PUSH.merge(Integrations::GithubApp::CI)
        body = { repositories: [ repository.split("/", 2).last ], permissions: }
        minted = http.post("#{API}/app/installations/#{values['id']}/access_tokens", body: body.to_json, headers: headers(@jwt).merge("Content-Type" => "application/json"))
        return failed("GitHub wouldn't mint a token for #{repository} with Contents and Pull requests (read/write), Actions and Metadata (read): #{said(minted, 'message')}") unless minted.status == 201

        token = secret("infrastructure_token", minted.json.fetch("token").to_s)
        name, file = Integrations::Github::REQUIRED.first
        runs = get("/repos/#{repository}/actions/workflows/#{file}/runs?per_page=1", token)
        revoke(token)
        return passed("Reads #{name}'s workflow runs on #{repository}") if runs.ok?

        failed("Can't read #{name}'s workflow runs on #{repository} (.github/workflows/#{file} on its default branch): #{said(runs, 'message')}")
      end

      # The infrastructure repository's token, revoked once read with. Best effort: it expires within the hour anyway.
      def revoke(token)
        http.delete("#{API}/installation/token", headers: headers(token))
      rescue Http::Unreachable
        nil
      end

      def pluralize(count, one, many) = "#{count} #{count == 1 ? one : many}"

      # Every page of a listing, up to PAGES, or a stop naming what couldn't be listed.
      def paged(path, bearer)
        (1..PAGES).each_with_object([]) do |page, found|
          response = get("#{path}?per_page=100&page=#{page}", bearer)
          stop("Couldn't list #{path.delete_prefix('/').tr('/', ' ')}: #{said(response, 'message')}") unless response.ok?
          listed = yield(response).select { _1.is_a?(Hash) }
          found.concat(listed)
          break found if listed.size < 100
          stop("Couldn't list every one of #{path.delete_prefix('/').tr('/', ' ')} (over #{PAGES * 100})") if page == PAGES
        end
      end

      def post(path, body)
        response = http.post("#{API}#{path}", body: body.to_json, headers: headers(@jwt).merge("Content-Type" => "application/json"))
        stop("GitHub wouldn't mint an installation token: #{said(response, 'message')}") unless response.status == 201
        response.json.fetch("token").to_s
      end

      def get(path, bearer) = http.get("#{API}#{path}", headers: headers(bearer))

      def headers(bearer) = { "Authorization" => "Bearer #{bearer}", "Accept" => "application/vnd.github+json", "X-GitHub-Api-Version" => "2022-11-28" }
    end
  end
end
