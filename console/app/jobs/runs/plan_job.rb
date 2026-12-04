module Runs
  # terraform plan for one project's root, from main (P1-IMPORT, FR-1.2; FR-2.x plans requests' pull requests later).
  # Read-only: a plan changes nothing. It refreshes state from vSphere and Cloudflare, so its JSON says what each VM
  # really is; the worker records that on the project's instances (Instance) and keeps the plan's summary on the run.
  #
  # Credentials come from the integrations, only here on the worker (ADR 0003, ADR 0012): vSphere and Cloudflare as
  # TF_VAR_*, the state bucket's key as GOOGLE_CREDENTIALS, and GitHub's token as an HTTP header for git, all in the
  # tools' environment, never on a command line. Each is masked in the log. Plain values come from git.
  class PlanJob < RunJob
    job_type "plan"
    parameter :project, :project

    limits_concurrency to: 1, key: ->(run_id) { "plan:#{Run.find(run_id).project}" }, duration: 1.hour

    NEEDED = %w[github vsphere cloudflare state_bucket].freeze
    WORKSPACES = -> { Rails.root.join("storage/runs") }
    PLUGIN_CACHE = -> { Rails.root.join("storage/terraform-plugins") }

    def secrets_for(_run)
      @integrations = NEEDED.index_with { Integration.for(_1) }
      missing = @integrations.reject { |_, integration| integration.set_up? }.values.map(&:label)
      raise Runs::Failure.new("error", "#{missing.to_sentence} #{missing.one? ? 'is' : 'are'} not set up in Settings, Integrations") if missing.any?

      @credentials = @integrations.transform_values(&:credential)
      {
        # The token as git sends it, too: the header holds it base64-encoded with its user name.
        "github_token" => @credentials["github"], "github_header" => Base64.strict_encode64("x-access-token:#{@credentials['github']}"),
        "vsphere_password" => @credentials["vsphere"],
        "cloudflare_api_token" => @credentials["cloudflare"]
      }.merge(Integrations::Checks::StateBucket.secrets(@credentials["state_bucket"], "state_bucket_key"))
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    def execute(run, log)
      workspace = WORKSPACES.().join(run.id.to_s)
      FileUtils.rm_rf(workspace)
      FileUtils.mkdir_p([ workspace, PLUGIN_CACHE.() ])
      commit = clone(run, log, workspace)
      root = workspace.join("repo/tf-config/projects", run.project)
      raise Runs::Failure.new("error", "main has no project #{run.project} (tf-config/projects/#{run.project})") unless root.directory?

      plan = terraform(run, log, workspace, root)
      Runs::InstanceSync.new(run:, project: run.project, plan:, now: Time.current).call
      run.update_columns(commit_sha: commit, summary: plan.summary)
      log.console(plan.summary)
    ensure
      FileUtils.rm_rf(workspace) if workspace
    end

    private

    def clone(run, log, workspace)
      repository = @integrations["github"].settings.fetch("repository")
      header = "AUTHORIZATION: basic #{Base64.strict_encode64("x-access-token:#{@credentials['github']}")}"
      git_env = { "GIT_TERMINAL_PROMPT" => "0", "GIT_CONFIG_COUNT" => "1",
                  "GIT_CONFIG_KEY_0" => "http.https://github.com/.extraheader", "GIT_CONFIG_VALUE_0" => header }
      command(log).run([ "git", "clone", "--depth", "1", "--branch", "main", "--single-branch", "https://github.com/#{repository}.git", "repo" ],
                       env: git_env, chdir: workspace.to_s)
      head = workspace.join("head")
      command(log).run(%w[git rev-parse HEAD], chdir: workspace.join("repo").to_s, stdout_to: head.to_s)
      sha = head.read.strip
      raise Runs::Failure.new("error", "git gave no commit") unless sha.match?(/\A[0-9a-f]{40}\z/)

      run.update_columns(commit_sha: sha)
      sha
    end

    def terraform(_run, log, workspace, root)
      vsphere = @integrations["vsphere"].settings
      env = {
        "TF_IN_AUTOMATION" => "1", "TF_INPUT" => "0", "CHECKPOINT_DISABLE" => "1", "TF_PLUGIN_CACHE_DIR" => PLUGIN_CACHE.().to_s,
        "GOOGLE_CREDENTIALS" => @credentials["state_bucket"],
        "TF_VAR_vsphere_server" => vsphere.fetch("server"), "TF_VAR_vsphere_user" => vsphere.fetch("user"),
        "TF_VAR_vsphere_password" => @credentials["vsphere"], "TF_VAR_cloudflare_api_token" => @credentials["cloudflare"]
      }
      shared = workspace.join("repo/tf-config/shared.tfvars")
      var_files = shared.file? ? [ "-var-file=#{shared}" ] : []
      tool = command(log, timeout: 30.minutes)
      tool.run(%w[terraform init -input=false -no-color], env:, chdir: root.to_s)
      status = tool.run([ "terraform", "plan", "-input=false", "-no-color", "-lock-timeout=120s", "-detailed-exitcode", "-out=plan.tfplan", *var_files ],
                        env:, chdir: root.to_s, allow_failure: true)
      raise Runs::Failure.new("exit_status", "terraform plan exited with status #{status}", exit_status: status) unless [ 0, 2 ].include?(status)

      json = workspace.join("plan.json")
      tool.run(%w[terraform show -json -no-color plan.tfplan], env:, chdir: root.to_s, stdout_to: json.to_s)
      Runs::TerraformPlan.parse(json.read)
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "terraform show gave no JSON plan")
    end
  end
end
