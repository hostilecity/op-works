module Runs
  # terraform plan for one project's root, from main (P1-IMPORT, FR-1.2; FR-2.x plans requests' pull requests later).
  # Read-only: a plan changes nothing. It refreshes state from vSphere and Cloudflare, so its JSON says what each VM
  # really is; the worker records that on the project's instances (Instance) and keeps the plan's summary on the run.
  #
  # Credentials come from the integrations, only here on the worker (ADR 0003, ADR 0012): the passwords and tokens as
  # TF_VAR_* and GOOGLE_CREDENTIALS, GitHub's token as an HTTP header for git, all in the tools' environment, never on a
  # command line, and masked in the log. Where they go is not git's to say (review R76-2): the vSphere server and user are
  # given as -var after every var file, a committed value for any credential-bound variable fails the run, and the
  # host's certificate is checked before Terraform talks to it (R76-1): against the integration's pin, or the system's
  # CAs, never skipped.
  class PlanJob < RunJob
    job_type "plan"
    parameter :project, :project

    # Longer than a plan can take: git's two steps and Terraform's three, at their timeouts (review R76-6).
    GIT_TIMEOUT = 5.minutes
    TERRAFORM_TIMEOUT = 30.minutes
    limits_concurrency to: 1, key: ->(run_id) { "plan:#{Run.find(run_id).project}" }, duration: 2.hours

    NEEDED = %w[github vsphere cloudflare state_bucket].freeze
    # Variables only the worker may set. A committed value for any of them would steer a credential elsewhere.
    BOUND_VARIABLES = %w[vsphere_server vsphere_user vsphere_password vsphere_allow_unverified_ssl cloudflare_api_token].freeze
    WORKSPACES = -> { Rails.root.join("storage/runs") }
    PLUGIN_CACHE = -> { Rails.root.join("storage/terraform-plugins") }

    # When the worker starts: removes the workspaces of runs that have ended, which a KILL or crash left with plan
    # files that hold credentials (review R76-4). A run another worker is still running keeps its own.
    def self.sweep_workspaces!
      root = WORKSPACES.()
      return 0 unless root.directory?

      dirs = root.children.select(&:directory?)
      live = Run.where(id: dirs.map { _1.basename.to_s }.grep(/\A\d+\z/), state: %w[queued running]).pluck(:id).map(&:to_s)
      dirs.reject { live.include?(_1.basename.to_s) }.each { FileUtils.rm_rf(_1) }.size
    end

    def secrets_for(_run)
      @integrations = NEEDED.index_with { Integration.for(_1) }
      missing = @integrations.reject { |_, integration| integration.set_up? }.values.map(&:label)
      raise Runs::Failure.new("error", "#{missing.to_sentence} #{missing.one? ? 'is' : 'are'} not set up in Settings, Integrations") if missing.any?

      @credentials = @integrations.transform_values(&:credential)
      # The token as git sends it, too: base64 with its user name, built once so what is masked is what is sent.
      @git_auth = Base64.strict_encode64("x-access-token:#{@credentials['github']}")
      {
        "github_token" => @credentials["github"], "github_header" => @git_auth,
        "vsphere_password" => @credentials["vsphere"], "cloudflare_api_token" => @credentials["cloudflare"]
      }.merge(Integrations::Checks::StateBucket.secrets(@credentials["state_bucket"], "state_bucket_key"))
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    def execute(run, log)
      workspace = WORKSPACES.().join(run.id.to_s)
      FileUtils.rm_rf(workspace)
      FileUtils.mkdir_p([ workspace.join("home"), PLUGIN_CACHE.() ])
      # Terraform reads no CLI configuration from the repository or anywhere else (review R76-7).
      workspace.join("terraformrc").write("")
      commit = clone(run, log, workspace)
      root = workspace.join("repo/tf-config/projects", run.project)
      raise Runs::Failure.new("error", "main has no project #{run.project} (tf-config/projects/#{run.project})") unless root.directory?

      refuse_bound_values!(workspace, root)
      plan = terraform(log, workspace, root)
      Runs::InstanceSync.new(run:, project: run.project, plan:, now: Time.current).call
      run.update_columns(commit_sha: commit, summary: plan.summary)
      log.console(plan.summary)
    ensure
      FileUtils.rm_rf(workspace) if workspace
    end

    private

    def base_env(workspace)
      { "HOME" => workspace.join("home").to_s, "GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => "/dev/null" }
    end

    def clone(run, log, workspace)
      repository = @integrations["github"].settings.fetch("repository")
      git_env = base_env(workspace).merge("GIT_TERMINAL_PROMPT" => "0", "GIT_CONFIG_COUNT" => "1",
                                          "GIT_CONFIG_KEY_0" => "http.https://github.com/.extraheader",
                                          "GIT_CONFIG_VALUE_0" => "AUTHORIZATION: basic #{@git_auth}")
      git = command(log, timeout: GIT_TIMEOUT)
      git.run([ "git", "clone", "--depth", "1", "--branch", "main", "--single-branch", "https://github.com/#{repository}.git", "repo" ],
              env: git_env, chdir: workspace.to_s)
      head = workspace.join("head")
      git.run(%w[git rev-parse HEAD], env: base_env(workspace), chdir: workspace.join("repo").to_s, stdout_to: head.to_s)
      sha = head.read.strip
      raise Runs::Failure.new("error", "git gave no commit") unless sha.match?(/\A[0-9a-f]{40}\z/)

      run.update_columns(commit_sha: sha)
      sha
    end

    # A committed value for a credential-bound variable fails the run before any credential is used.
    def refuse_bound_values!(workspace, root)
      files = [ workspace.join("repo/tf-config/shared.tfvars"), *root.glob("*.tfvars"), *root.glob("*.tfvars.json") ].select(&:file?)
      pattern = /^\s*"?(#{BOUND_VARIABLES.join('|')})"?\s*[=:]/
      found = files.filter_map { |file| (name = file.read[pattern, 1]) && "#{name} in #{file.relative_path_from(workspace.join('repo'))}" }
      return if found.empty?

      raise Runs::Failure.new("error", "#{found.to_sentence} is set in git: credentials and where they go come from Settings, Integrations (ADR 0012)")
    end

    def terraform(log, workspace, root)
      vsphere = @integrations["vsphere"].settings
      env = base_env(workspace).merge(
        "TF_IN_AUTOMATION" => "1", "TF_INPUT" => "0", "CHECKPOINT_DISABLE" => "1", "TF_PLUGIN_CACHE_DIR" => PLUGIN_CACHE.().to_s,
        "TF_CLI_CONFIG_FILE" => workspace.join("terraformrc").to_s, "GOOGLE_CREDENTIALS" => @credentials["state_bucket"],
        "TF_VAR_vsphere_password" => @credentials["vsphere"], "TF_VAR_cloudflare_api_token" => @credentials["cloudflare"]
      ).merge(trust_vsphere(workspace, vsphere))
      tool = command(log, timeout: TERRAFORM_TIMEOUT)
      with_plugin_cache { tool.run(%w[terraform init -input=false -no-color], env:, chdir: root.to_s) }
      status = tool.run([ "terraform", "plan", "-input=false", "-no-color", "-lock=false", "-detailed-exitcode", "-out=plan.tfplan",
                          *var_files(workspace, root), "-var=vsphere_server=#{vsphere.fetch('server')}", "-var=vsphere_user=#{vsphere.fetch('user')}",
                          "-var=vsphere_allow_unverified_ssl=false" ], env:, chdir: root.to_s, allow_failure: true)
      raise Runs::Failure.new("exit_status", "terraform plan exited with status #{status}", exit_status: status) unless [ 0, 2 ].include?(status)

      json = workspace.join("plan.json")
      tool.run(%w[terraform show -json -no-color plan.tfplan], env:, chdir: root.to_s, stdout_to: json.to_s)
      text = json.read
      json.delete # it holds every variable in clear: gone as soon as it is read
      Runs::TerraformPlan.parse(text)
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "terraform show gave no JSON plan")
    end

    # Shared values first, then the project's own again so they win (review R76-2). The worker's -var flags come after both.
    def var_files(workspace, root)
      [ workspace.join("repo/tf-config/shared.tfvars"), root.join("terraform.auto.tfvars") ].select(&:file?).map { "-var-file=#{_1}" }
    end

    # The ESXi host's certificate, checked before Terraform sends it the password (review R76-1). With a pin, the
    # certificate the host presents must match it, and Terraform trusts that certificate alone (Go reads SSL_CERT_FILE);
    # without one, Terraform checks the host against the system's CAs.
    def trust_vsphere(workspace, vsphere)
      pin = vsphere["certificate_sha256"]
      return {} unless pin

      host, port = vsphere.fetch("server").split(":", 2)
      certificate = Integrations::Http.peer_certificate(host, (port || 443).to_i)
      presented = Integrations::Http.fingerprint(certificate)
      unless ActiveSupport::SecurityUtils.secure_compare(presented, pin)
        raise Runs::Failure.new("error", "#{host}'s certificate (SHA-256 #{presented}) isn't the pinned one: nothing was sent")
      end

      trusted = workspace.join("vsphere.pem")
      trusted.write(certificate.to_pem)
      { "SSL_CERT_FILE" => trusted.to_s }
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", e.message)
    end

    # One terraform init at a time writes the shared plugin cache, which Terraform doesn't make safe for concurrent use
    # (review R76-5). A file lock, so it holds across the workers of an overlapping deploy, which share the volume.
    def with_plugin_cache(&)
      File.open(PLUGIN_CACHE.().join(".lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        yield
      end
    end
  end
end
