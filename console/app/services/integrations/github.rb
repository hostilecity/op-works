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
    # A whole workflow run passes only on success: one that ran nothing ends skipped (review R99-2).
    WORKFLOW_PASSING = %w[success].freeze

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

    # :passed when every required workflow finished as passing on the change's own pull request at sha, :missing while
    # none has a run yet (a pull request just opened, before GitHub starts them), :pending while one hasn't run or
    # finished, or [:failed, names] (with :cancelled when cancellations were the only failures). Runs from forks
    # or other branches on the same commit don't count, so nobody else can block a change (review R99-1).
    # A re-run replaces its run's result; another run on sha that failed or was cancelled still blocks (review R99-5).
    def checks(sha, branch:)
      results = REQUIRED.map do |name, file|
        response = call(:get, "/repos/#{@repository}/actions/workflows/#{file}/runs?head_sha=#{sha}&branch=#{ERB::Util.url_encode(branch)}&event=pull_request&per_page=100")
        refuse(response, "read the checks on #{sha[0, 7]}") unless response.ok?
        all = Array(response.json["workflow_runs"])
        raise Runs::Failure.new("error", "GitHub has more runs of #{name} on #{sha[0, 7]} than one page: nothing was merged") if response.json["total_count"].to_i > all.size # R99-4

        runs = all.select { ours?(_1, sha, branch) }
        next :missing if runs.empty?
        next :pending if runs.any? { _1["status"] != "completed" }

        failing = runs.reject { WORKFLOW_PASSING.include?(_1["conclusion"]) }
        next :passed if failing.empty?

        failing.all? { _1["conclusion"] == "cancelled" } ? [ name, :cancelled ] : [ name, :failed ]
      end
      return :missing if results.all?(:missing)
      return :pending if results.include?(:pending) || results.include?(:missing)

      failed = results - [ :passed ]
      return :passed if failed.empty?

      [ :failed, failed.map(&:first), (:cancelled if failed.all? { _1.last == :cancelled }) ].compact
    end

    # The merge commit of a pull request merged at head, or nil: for a merge whose answer was lost (review R88-2).
    def merged_commit(number, head:)
      response = call(:get, "/repos/#{@repository}/pulls/#{number}")
      refuse(response, "read pull request ##{number}") unless response.ok?
      pull = response.json
      sha = pull["merge_commit_sha"].to_s
      pull["merged"] == true && pull.dig("head", "sha") == head && sha.match?(/\A[0-9a-f]{40}\z/) ? sha : nil
    end

    # Closes an unmerged pull request (ACCESS-SEGMENTS part 5: a released change's), only if it is the change's own: from
    # branch in this repository, into main (review of #232); any other is refused, untouched. :closed, :already_closed,
    # or :merged, which is left alone: a merged pull request's change is on main.
    def close_pull(number, branch:)
      response = call(:get, "/repos/#{@repository}/pulls/#{number}")
      refuse(response, "read pull request ##{number}") unless response.ok?
      pull = response.json
      ours = pull.dig("head", "ref") == branch && pull.dig("head", "repo", "full_name").to_s.casecmp?(@repository) && pull.dig("base", "ref") == "main"
      raise Runs::Failure.new("refused", "pull request ##{number} isn't the change's own (from #{branch} in #{@repository} into main): nothing was closed") unless ours
      return :merged if pull["merged"] == true
      return :already_closed if pull["state"] == "closed"

      closed = call(:patch, "/repos/#{@repository}/pulls/#{number}", { state: "closed" })
      refuse(closed, "close pull request ##{number}") unless closed.ok?
      :closed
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

    def ours?(run, sha, branch)
      run["head_sha"] == sha && run["event"] == "pull_request" && run["head_branch"] == branch &&
        run.dig("head_repository", "full_name").to_s.casecmp?(@repository)
    end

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
