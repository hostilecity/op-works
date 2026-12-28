module Integrations
  # The worker's GitHub client for changes (P2-APPROVE-APPLY, ADR 0001): open a pull request, read its checks, merge it.
  # Only on the worker. For the infrastructure repository, each use (a method below) gets an installation token the
  # GitHub App mints for it alone (GITHUB-APP-REPLACES-TOKEN), narrowed to the repository and to Contents and Pull
  # requests, read and write, for pull requests, Pull requests, read only, to read one, or Actions and Metadata, read
  # only, for CI, and revoked once the use is over; a runner's jobs are read with the token the runner's read was given.
  # Every failure becomes Runs::Failure with GitHub's own short message, never a header or a token.
  class Github
    API = "https://api.github.com".freeze
    PASSING = %w[success neutral skipped].freeze
    # The workflows that must pass before a merge (FR-S.2), by their files, so another workflow given the same name
    # doesn't count (review R88-3): the ones branch protection requires on main (docs/backlog/specs/ops-actions-lockdown.md),
    # so GitHub never refuses a merge for one still running (review of #253). Console CI always runs, and passes when
    # console/ wasn't touched. Read through Actions, which the app's CI token holds, not Checks, nor branch protection,
    # which needs Administration. Infra CI first: Settings' connection test reads it.
    REQUIRED = { "Infra CI" => "infra-ci.yml", "Console CI" => "console-ci.yml" }.freeze
    # A whole workflow run passes only on success: one that ran nothing ends skipped (review R99-2).
    WORKFLOW_PASSING = %w[success].freeze

    # The pull request's head moved after the approval: GitHub refused the merge, so nothing was merged.
    class HeadMoved < Runs::Failure; end

    # GitHub answered that the pull request can't be merged now: nothing was merged.
    class MergeRefused < Runs::Failure; end

    # app: the GitHub App's client (Integrations::GithubApp), which mints each use's token; or token: one token for every
    # use.
    def initialize(repository:, app: nil, token: nil, beat: -> { })
      @repository = repository
      @app = app
      @token = token
      @http = Http.new(beat:)
    end

    # Opens a pull request from branch to main. Returns { number:, url: }.
    # GitHub refuses a second one for a branch (422): when it opened the first and its answer was lost, that one is used.
    def open_pull(branch:, title:, body:)
      using(GithubApp::PUSH) do
        response = call(:post, "/repos/#{@repository}/pulls", { title:, body:, head: branch, base: "main", maintainer_can_modify: false })
        if response.status == 422 && (number = open_pull_from(branch))
          next update_pull(number, branch:, title:, body:)
        end

        refuse(response, "open the pull request") unless response.status == 201
        { number: Integer(response.json.fetch("number")), url: response.json.fetch("html_url").to_s }
      end
    end

    # Each required workflow's state on the change's own pull request at sha, by name: that of its newest run (run_state),
    # :passed, :failed or :cancelled once it finished, :pending until then, or :missing when it has none yet (a pull
    # request just opened, before GitHub starts them). Runs from forks or other branches on the same commit don't count, so
    # nobody else can block a change (review R99-1), nor pass it. A re-run replaces its run's result; a newer run, as when
    # the pull request is closed and opened again, takes the place of every one before it, whatever they were.
    def check_states(sha, branch:)
      using(GithubApp::CI) do
        REQUIRED.to_h do |name, file|
          response = call(:get, "/repos/#{@repository}/actions/workflows/#{file}/runs?head_sha=#{sha}&branch=#{ERB::Util.url_encode(branch)}&event=pull_request&per_page=100")
          refuse(response, "read the checks on #{sha[0, 7]}") unless response.ok?
          all = Array(response.json["workflow_runs"])
          raise Runs::Failure.new("error", "GitHub has more runs of #{name} on #{sha[0, 7]} than one page: nothing was merged") if response.json["total_count"].to_i > all.size # R99-4

          runs = all.select { ours?(_1, sha, branch) }
          [ name, run_state(runs) ]
        end
      end
    end

    # What the states add up to: [:failed, names] (with :cancelled when cancellations were the only failures) as soon as
    # one failed, whatever else still runs (review of #253); else :missing while none has a run, :pending while one
    # hasn't finished, and :passed when all passed.
    def self.verdict(states)
      failed = states.select { |_, state| %i[failed cancelled].include?(state) }
      return [ :failed, failed.keys, (:cancelled if failed.values.all?(:cancelled)) ].compact if failed.any?
      return :missing if states.values.all?(:missing)
      return :pending if states.values.any? { _1 != :passed }

      :passed
    end

    def checks(sha, branch:) = self.class.verdict(check_states(sha, branch:))

    # The merge commit of a pull request merged at head, or nil: for a merge whose answer was lost (review R88-2).
    def merged_commit(number, head:)
      using(GithubApp::PULL_READ) do
        pull = pull(number)
        sha = pull["merge_commit_sha"].to_s
        pull["merged"] == true && pull.dig("head", "sha") == head && sha.match?(/\A[0-9a-f]{40}\z/) ? sha : nil
      end
    end

    # The merge commit of the change's own pull request, merged at any head, or nil when it isn't merged.
    def merge_of(number, branch:)
      using(GithubApp::PULL_READ) do
        pull = own_pull(number, branch:, what: "done")
        sha = pull["merge_commit_sha"].to_s
        pull["merged"] == true && sha.match?(/\A[0-9a-f]{40}\z/) ? sha : nil
      end
    end

    # The head a merged pull request was merged at, whatever it is, or nil when it isn't merged.
    def merged_head(number)
      using(GithubApp::PULL_READ) do
        pull = pull(number)
        pull["merged"] == true ? pull.dig("head", "sha").to_s : nil
      end
    end

    # Closes an unmerged pull request (ACCESS-SEGMENTS part 5: a released change's), only if it is the change's own: from
    # branch in this repository, into main (review of #232); any other is refused, untouched. :closed, :already_closed,
    # or :merged, which is left alone: a merged pull request's change is on main. comment: said on the pull request first,
    # why the console closes it (CHANGE-PR-CLEANUP), unless the console said so already (a close that failed before, or a
    # pull_close run and a sweep at once); a comment GitHub refuses doesn't stop the close. Its branch stays.
    def close_pull(number, branch:, comment: nil)
      using(GithubApp::PUSH) do
        pull = own_pull(number, branch:, what: "closed")
        return :merged if pull["merged"] == true
        return :already_closed if pull["state"] == "closed"

        comment!(number, comment) if comment && !commented?(number)
        closed = call(:patch, "/repos/#{@repository}/pulls/#{number}", { state: "closed" })
        refuse(closed, "close pull request ##{number}") unless closed.ok?
        closed.json.is_a?(Hash) && closed.json["merged"] == true ? :merged : :closed # merged since it was read
      end
    end

    # Brings the change's own open pull request's title and body up to date (ACCESS-V3: an access change that took another
    # operation). Refused for one that isn't the change's own, or is closed or merged. Returns { number:, url: }.
    def update_pull(number, branch:, title:, body:)
      using(GithubApp::PUSH) do
        pull = pull(number)
        ours = pull.dig("head", "ref") == branch && pull.dig("head", "repo", "full_name").to_s.casecmp?(@repository) && pull.dig("base", "ref") == "main"
        raise Runs::Failure.new("refused", "pull request ##{number} isn't the change's own (from #{branch} in #{@repository} into main)") unless ours
        raise Runs::Final.new("refused", "pull request ##{number} was closed on GitHub: make a new request if it's still needed") unless pull["state"] == "open" && pull["merged"] != true

        response = call(:patch, "/repos/#{@repository}/pulls/#{number}", { title:, body: })
        refuse(response, "update pull request ##{number}") unless response.ok?
        { number:, url: pull["html_url"].to_s }
      end
    end

    # Where the change's own pull request stands (CHANGE-PR-CLEANUP): :merged, :closed, :conflicted (open, and GitHub
    # says it conflicts with main, so it can never merge) or :open. Another pull request is refused, as close_pull does.
    def pull_status(number, branch:)
      using(GithubApp::PULL_READ) do
        pull = own_pull(number, branch:, what: "planned")
        return :merged if pull["merged"] == true
        return :closed if pull["state"] == "closed"

        conflicted?(pull) ? :conflicted : :open
      end
    end

    # Whether the pull request conflicts with main: GitHub's definite answer only, never its "not computed yet" (null).
    def conflicted?(pull) = pull["mergeable"] == false && pull["mergeable_state"] == "dirty"

    def pull_conflicted?(number) = using(GithubApp::PULL_READ) { conflicted?(pull(number)) }

    # The console's open pull requests into main (CHANGE-PR-CLEANUP): those from a console/change-<id> branch in this
    # repository, as [{ number:, branch:, change_id: }]. Every other one is left out, never touched.
    CHANGE_BRANCH = %r{\Aconsole/change-([1-9][0-9]{0,17})\z}
    PULL_PAGES = 10
    # The start of every comment the console leaves on a pull request it closes (ChangeRequest#pull_close_note).
    CLOSE_MARK = "Closed by the Homelab Cloud console"

    def open_change_pulls
      using(GithubApp::PUSH) do
        (1..PULL_PAGES).each_with_object([]) do |page, found|
          response = call(:get, "/repos/#{@repository}/pulls?state=open&base=main&per_page=100&page=#{page}")
          refuse(response, "list the open pull requests") unless response.ok?
          pulls = Array(response.json)
          pulls.each do |pull|
            id = pull.dig("head", "ref").to_s[CHANGE_BRANCH, 1]
            found << { number: Integer(pull.fetch("number")), branch: pull.dig("head", "ref"), change_id: Integer(id) } if id && pull.dig("head", "repo", "full_name").to_s.casecmp?(@repository)
          end
          break found if pulls.size < 100
          raise Runs::Failure.new("error", "GitHub lists more than #{PULL_PAGES * 100} open pull requests: the sweep reads at most #{PULL_PAGES} pages") if page == PULL_PAGES
        end
      end
    end

    # Merges the pull request if its head is still sha, so nothing pushed after the approval is merged. Returns the merge
    # commit's id.
    def merge(number, sha:, title:)
      using(GithubApp::PUSH) do
        response = call(:put, "/repos/#{@repository}/pulls/#{number}/merge", { sha:, merge_method: "merge", commit_title: title })
        raise HeadMoved.new("error", "the pull request's head moved after the approval: nothing was merged") if response.status == 409
        # Not mergeable (405), as while a required check runs or after a review is dismissed, or refused as invalid (422):
        # GitHub's definite no, so nothing was merged.
        raise MergeRefused.new("refused", "GitHub refused to merge pull request ##{number} (#{answer(response)})") if [ 405, 422 ].include?(response.status)
        refuse(response, "merge pull request ##{number}") unless response.ok? && response.json["merged"] == true

        merged = response.json.fetch("sha").to_s
        raise Runs::Failure.new("error", "GitHub gave no merge commit") unless merged.match?(/\A[0-9a-f]{40}\z/)

        merged
      end
    end

    # A self-hosted runner's jobs (SERVICE-TABS-RUNNER), with Actions read alone: GitHub lists jobs by workflow run, not
    # by runner, so this lists the repository's runs created since since (newest first, up to RUN_PAGES pages) and reads
    # the jobs of each run not in known ("id/attempt" of a completed run read before: its jobs can't change), at most
    # max_reads of them, keeping the jobs runner ran (a runner's name, or the names of an install's runners). Returns { jobs:, seen:, read:, completed:, complete:,
    # listed_all:, errors: }: seen, every run listed ("id/attempt"); read, the runs whose jobs were read; completed, those
    # of them that had finished; listed_all, false when the week has more runs than RUN_PAGES list (only the
    # newest are ever read); complete, false when max_reads stopped it (the next read goes on); errors, GitHub's answer for each run whose jobs couldn't be read (it is tried
    # again next time, and the others are kept). Runs::Failure only when the runs can't be listed.
    RUN_PAGES = 3
    JOB_PAGES = 5

    def runner_jobs(runner:, since:, known: [], max_reads: 40)
      using(GithubApp::CI) do
        runs = []
        listed_all = true
        (1..RUN_PAGES).each do |page|
          response = call(:get, "/repos/#{@repository}/actions/runs?created=%3E%3D#{since.utc.to_date.iso8601}&per_page=100&page=#{page}")
          refuse(response, "list the workflow runs") unless response.ok?
          listed = Array(response.json["workflow_runs"]).select { _1.is_a?(Hash) && _1["id"].is_a?(Integer) }
          runs.concat(listed)
          break if listed.size < 100

          listed_all = false if page == RUN_PAGES
        end
        unread = runs.reject { _1["status"] == "completed" && known.include?(run_key(_1)) }
        found = { jobs: [], seen: runs.map { run_key(_1) }, read: [], completed: [], listed_all:, complete: unread.size <= max_reads, errors: [] }
        unread.first(max_reads).each do |run|
          jobs = run_jobs(run["id"])
          next found[:errors] << jobs if jobs.is_a?(String)

          found[:read] << run_key(run)
          found[:completed] << run_key(run) if run["status"] == "completed"
          found[:jobs].concat(jobs.select { Array(runner).include?(_1["runner_name"]) }.map { runner_job(run, _1) })
        end
        found
      end
    end

    private

    def run_key(run) = "#{run['id']}/#{run['run_attempt'] || 1}"

    # Every job of one workflow run's latest attempt, following its pages, or GitHub's answer in words when it fails.
    def run_jobs(id)
      (1..JOB_PAGES).each_with_object([]) do |page, jobs|
        response = call(:get, "/repos/#{@repository}/actions/runs/#{id}/jobs?per_page=100&page=#{page}")
        return "the jobs of workflow run #{id}: #{answer(response)}" unless response.ok?

        listed = Array(response.json["jobs"]).select { _1.is_a?(Hash) }
        jobs.concat(listed)
        break jobs if listed.size < 100
      end
    rescue Runs::Failure, Http::Unreachable => e
      "the jobs of workflow run #{id}: #{e.message}"
    end

    # What the runner's tab shows of one job, and nothing else of GitHub's answer.
    def runner_job(run, job)
      { "id" => job["id"], "run" => run_key(run), "run_number" => run["run_number"], "repository" => @repository, "runner" => job["runner_name"].to_s.first(100),
        "workflow" => (job["workflow_name"] || run["name"]).to_s.first(100),
        "name" => job["name"].to_s.first(100), "branch" => (job["head_branch"] || run["head_branch"]).to_s.first(100),
        "sha" => (job["head_sha"] || run["head_sha"]).to_s.first(40), "event" => run["event"].to_s.first(40), "status" => job["status"].to_s.first(20),
        "conclusion" => job["conclusion"]&.to_s&.first(20), "started_at" => job["started_at"], "completed_at" => job["completed_at"],
        "url" => job["html_url"].to_s.start_with?("https://github.com/") ? job["html_url"].to_s.first(300) : nil }
    end

    # The state of one workflow's newest run: the highest run number, which a re-run keeps, then its latest attempt.
    def run_state(runs)
      newest = runs.max_by { [ _1["run_number"].to_i, _1["run_attempt"].to_i ] } or return :missing
      return :pending if newest["status"] != "completed"
      return :passed if WORKFLOW_PASSING.include?(newest["conclusion"])

      newest["conclusion"] == "cancelled" ? :cancelled : :failed
    end

    def pull(number)
      response = call(:get, "/repos/#{@repository}/pulls/#{number}")
      refuse(response, "read pull request ##{number}") unless response.ok?
      response.json
    end

    # The pull request, if it's the change's own: from branch in this repository, into main (review of #232).
    def own_pull(number, branch:, what:)
      pull = pull(number)
      ours = pull.dig("head", "ref") == branch && pull.dig("head", "repo", "full_name").to_s.casecmp?(@repository) && pull.dig("base", "ref") == "main"
      raise Runs::Failure.new("refused", "pull request ##{number} isn't the change's own (from #{branch} in #{@repository} into main): nothing was #{what}") unless ours

      pull
    end

    # The number of the open pull request from branch into main, or nil.
    def open_pull_from(branch)
      head = ERB::Util.url_encode("#{@repository.split('/').first}:#{branch}")
      response = call(:get, "/repos/#{@repository}/pulls?state=open&base=main&head=#{head}")
      refuse(response, "list the branch's pull requests") unless response.ok?
      Array(response.json).find { _1.dig("head", "ref") == branch && _1.dig("head", "repo", "full_name").to_s.casecmp?(@repository) }&.then { Integer(_1.fetch("number")) }
    end

    # Whether the console has said why already (CLOSE_MARK), on the first page of comments. Unread, it says it again.
    def commented?(number)
      response = call(:get, "/repos/#{@repository}/issues/#{number}/comments?per_page=100")
      response.ok? && Array(response.json).any? { _1.is_a?(Hash) && _1["body"].to_s.start_with?(CLOSE_MARK) }
    rescue Runs::Failure, Http::Unreachable
      false
    end

    def comment!(number, body)
      call(:post, "/repos/#{@repository}/issues/#{number}/comments", { body: })
    rescue Runs::Failure
      nil # unreachable: the close still goes ahead, and fails on its own if GitHub can't be reached
    end

    def ours?(run, sha, branch)
      run["head_sha"] == sha && run["event"] == "pull_request" && run["head_branch"] == branch &&
        run.dig("head_repository", "full_name").to_s.casecmp?(@repository)
    end

    # The calls inside the block are one use, with one token: the one given, or one minted for permissions alone and
    # revoked when the use is over. A use inside another goes on with that one's token, which must hold its permissions.
    def using(permissions)
      return nested(permissions) { yield } if @bearer

      begin
        @permissions = permissions
        @bearer = @token || @app.repository_token(@repository, permissions)
        yield
      ensure
        @app.revoke(@bearer) if @bearer && !@token
        @bearer = nil
      end
    end

    def nested(permissions)
      held = permissions.all? { |permission, level| GithubApp.grants?(@permissions[permission], level) }
      raise ArgumentError, "a use needing #{permissions} inside one holding #{@permissions}" unless held

      yield
    end

    def call(method, path, body = nil)
      headers = { "Authorization" => "Bearer #{@bearer}", "Accept" => "application/vnd.github+json", "X-GitHub-Api-Version" => "2022-11-28" }
      return @http.get("#{API}#{path}", headers:) if method == :get

      @http.public_send(method, "#{API}#{path}", body: body.to_json, headers: headers.merge("Content-Type" => "application/json"))
    rescue Http::Unreachable => e
      raise Runs::Failure.new("error", "GitHub: #{e.message}")
    end

    def refuse(response, what) = raise(Runs::Failure.new("error", "GitHub wouldn't #{what} (#{answer(response)})"))

    # The status and GitHub's own short message, never a header or the token.
    def answer(response)
      said = begin
        Said.short(response.json["message"], @bearer, @token)
      rescue Http::Unreachable
        nil
      end
      "HTTP #{response.status}#{": #{said}" if said}"
    end
  end
end
