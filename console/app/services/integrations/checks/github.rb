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

        writable = get("/user/repos?per_page=100&affiliation=owner,collaborator,organization_member")
        return failed("Couldn't list the repositories the token reaches: #{said(writable, 'message')}") unless writable.ok?

        names = writable.json.select { _1.dig("permissions", "push") }.map { _1["full_name"] }
        others = names.reject { _1.casecmp?(repository) }
        others.empty? ? passed("Can write to #{repository} only") : failed("Can also write to #{others.first(5).join(', ')}#{' and more' if others.size > 5}: limit the token to #{repository} (NFR-1)")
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
