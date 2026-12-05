module Integrations
  module Checks
    # GitHub with a fine-grained token (NFR-1): it reads the repository and its pull requests, can write to this
    # repository and no other, and its expiry is recorded so Settings warns before it lapses.
    class Github < Check
      API = "https://api.github.com".freeze

      private

      def checks
        repository = @settings["repository"]
        stop("Not a fine-grained token: use one limited to #{repository} (NFR-1)") unless @credential.start_with?("github_pat_")

        response = get("/repos/#{repository}")
        stop("GitHub refused the token: #{said(response, 'message')}") if response.status == 401
        stop("The token can't see #{repository}: #{said(response, 'message')}") unless response.ok?
        expiry(response.header("github-authentication-token-expiration"))
        passed("Reads #{repository}")

        pulls = get("/repos/#{repository}/pulls?per_page=1&state=all")
        pulls.ok? ? passed("Reads its pull requests") : failed("Can't read its pull requests: #{said(pulls, 'message')} (needs pull requests access)")

        # Infra CI's result, read before a merge, from the same workflow the worker reads (Integrations::Github#checks, R99-3).
        name, file = Integrations::Github::REQUIRED.first
        runs = get("/repos/#{repository}/actions/workflows/#{file}/runs?per_page=1")
        if runs.ok? then passed("Reads #{name}'s workflow runs")
        elsif runs.status == 404 then failed("#{name}'s workflow (.github/workflows/#{file}) isn't on #{repository}'s default branch, or the token can't read Actions (needs Actions: Read-only)")
        else failed("Can't read #{name}'s workflow runs: #{said(runs, 'message')} (needs Actions: Read-only)")
        end

        names = private_repositories
        return if names.nil?

        others = names.reject { _1.casecmp?(repository) }
        others.empty? ? passed("Reaches no private repository but #{repository}") : failed("Also reaches #{others.first(5).join(', ')}#{' and more' if others.size > 5}: limit the token to #{repository} (NFR-1)")
      end

      MAX_PAGES = 10

      # Every private repository the token can see, following GitHub's pages (review R73-7); nil after a recorded failure.
      # Public ones prove nothing: every token sees them, and their "push" flag is the account's access, not the token's.
      def private_repositories
        names = []
        path = "/user/repos?per_page=100&affiliation=owner,collaborator,organization_member"
        MAX_PAGES.times do
          page = get(path)
          unless page.ok?
            failed("Couldn't list the repositories the token reaches: #{said(page, 'message')}")
            return nil
          end

          names += page.json.select { _1["private"] == true }.map { _1["full_name"] }
          following = page.header("link").to_s[/<#{Regexp.escape(API)}([^>]+)>;\s*rel="next"/, 1]
          return names unless following

          path = following
        end
        failed("Couldn't check every repository the token reaches (over #{MAX_PAGES * 100}): limit it to #{@settings['repository']} (NFR-1)")
        nil
      end

      def expiry(header)
        return passed("The token has no expiry date") if header.blank?

        @expires_at = Time.zone.parse(header)
        @expires_at ? passed("The token expires #{@expires_at.to_date.iso8601}") : passed("GitHub gave an expiry date that couldn't be read")
      rescue ArgumentError
        @expires_at = nil
        passed("GitHub gave an expiry date that couldn't be read")
      end

      def get(path) = http.get("#{API}#{path}", headers: { "Authorization" => "Bearer #{@credential}", "Accept" => "application/vnd.github+json", "X-GitHub-Api-Version" => "2022-11-28" })
    end
  end
end
