module Integrations
  # The worker's GitHub client for changes (P2-APPROVE-APPLY, ADR 0001): open a pull request, read its checks, merge it.
  # Only on the worker, with the GitHub integration's fine-grained token for one repository. Every failure becomes
  # Runs::Failure with GitHub's own short message, never a header or the token.
  class Github
    API = "https://api.github.com".freeze
    PASSING = %w[success neutral skipped].freeze
    # The workflow that must pass before a merge (FR-S.2), by its file, so another workflow given the same name doesn't
    # count (review R88-3). Read through Actions: a fine-grained token can't be given Checks, which only GitHub Apps get.
    REQUIRED = { "Infra CI" => "infra-ci.yml" }.freeze

    # The pull request's head moved after the approval: GitHub refused the merge, so nothing was merged.
    class HeadMoved < Runs::Failure; end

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

    # :passed when every required workflow finished as passing on sha, :pending while one hasn't run or finished, or
    # [:failed, names]. Every run of it on sha counts, so a cancelled or failed one isn't hidden by a later success.
    def checks(sha)
      results = REQUIRED.map do |name, file|
        response = call(:get, "/repos/#{@repository}/actions/workflows/#{file}/runs?head_sha=#{sha}&per_page=100")
        refuse(response, "read the checks on #{sha[0, 7]}") unless response.ok?
        runs = Array(response.json["workflow_runs"]).select { _1["head_sha"] == sha }
        next :pending if runs.empty? || runs.any? { _1["status"] != "completed" }

        runs.all? { PASSING.include?(_1["conclusion"]) } ? :passed : name
      end
      return :pending if results.include?(:pending)

      failed = results - [ :passed ]
      failed.empty? ? :passed : [ :failed, failed ]
    end

    # The merge commit of a pull request merged at head, or nil: for a merge whose answer was lost (review R88-2).
    def merged_commit(number, head:)
      response = call(:get, "/repos/#{@repository}/pulls/#{number}")
      refuse(response, "read pull request ##{number}") unless response.ok?
      pull = response.json
      sha = pull["merge_commit_sha"].to_s
      pull["merged"] == true && pull.dig("head", "sha") == head && sha.match?(/\A[0-9a-f]{40}\z/) ? sha : nil
    end

    # Merges the pull request if its head is still sha, so nothing pushed after the approval is merged. Returns the merge
    # commit's id.
    def merge(number, sha:, title:)
      response = call(:put, "/repos/#{@repository}/pulls/#{number}/merge", { sha:, merge_method: "merge", commit_title: title })
      raise HeadMoved.new("error", "the pull request's head moved after the approval: nothing was merged") if response.status == 409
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
