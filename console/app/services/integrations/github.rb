module Integrations
  # The worker's GitHub client for changes (P2-APPROVE-APPLY, ADR 0001): open a pull request, read its checks, merge it.
  # Only on the worker, with the GitHub integration's fine-grained token for one repository. Every failure becomes
  # Runs::Failure with GitHub's own short message, never a header or the token.
  class Github
    API = "https://api.github.com".freeze
    PASSING = %w[success neutral skipped].freeze

    def initialize(repository:, token:, beat: -> { })
      @repository = repository
      @token = token
      @http = Http.new(beat:)
    end

    # Opens a pull request from branch to main. Returns { number:, url: }.
    def open_pull(branch:, title:, body:)
      response = call(:post, "/repos/#{@repository}/pulls", { title:, body:, head: branch, base: "main", maintainer_can_modify: false })
      refuse(response, "open the pull request") unless response.status == 201
      { number: Integer(response.json.fetch("number")), url: response.json.fetch("html_url").to_s }
    end

    # :passed when every check run on sha finished as passing (and there is at least one), :pending while any runs, or
    # [:failed, names] with the ones that didn't pass. Infra CI must pass before the console merges (FR-S.2).
    def checks(sha)
      response = call(:get, "/repos/#{@repository}/commits/#{sha}/check-runs?per_page=100")
      refuse(response, "read the checks on #{sha[0, 7]}") unless response.ok?
      runs = Array(response.json["check_runs"])
      return :pending if runs.empty? || runs.any? { _1["status"] != "completed" }

      failed = runs.reject { PASSING.include?(_1["conclusion"]) }.map { _1["name"].to_s }
      failed.empty? ? :passed : [ :failed, failed ]
    end

    # Merges the pull request if its head is still sha, so nothing pushed after the approval is merged. Returns the merge
    # commit's id.
    def merge(number, sha:, title:)
      response = call(:put, "/repos/#{@repository}/pulls/#{number}/merge", { sha:, merge_method: "merge", commit_title: title })
      if response.status == 409
        raise Runs::Failure.new("error", "the pull request's head moved after the approval: nothing was merged")
      end
      refuse(response, "merge pull request ##{number}") unless response.ok? && response.json["merged"] == true

      merged = response.json.fetch("sha").to_s
      raise Runs::Failure.new("error", "GitHub gave no merge commit") unless merged.match?(/\A[0-9a-f]{40}\z/)

      merged
    end

    private

    def call(method, path, body = nil)
      headers = { "Authorization" => "Bearer #{@token}", "Accept" => "application/vnd.github+json", "X-GitHub-Api-Version" => "2022-11-28" }
      return @http.get("#{API}#{path}", headers:) if method == :get

      @http.public_send(method, "#{API}#{path}", body: body.to_json, headers: headers.merge("Content-Type" => "application/json"))
    rescue Http::Unreachable => e
      raise Runs::Failure.new("error", "GitHub: #{e.message}")
    end

    def refuse(response, what)
      said = begin
        response.json["message"].to_s.first(200).presence
      rescue Http::Unreachable
        nil
      end
      raise Runs::Failure.new("error", "GitHub wouldn't #{what} (HTTP #{response.status}#{": #{said}" if said})")
    end
  end
end
