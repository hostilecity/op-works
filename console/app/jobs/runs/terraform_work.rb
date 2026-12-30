module Runs
  # What the jobs that run Terraform share (plan, propose, apply): a workspace per run, a clone made with a token from
  # the GitHub App integration, the credentials, and terraform init, plan and apply.
  #
  # Credentials come from the integrations, only here on the worker (ADR 0003, ADR 0012): the passwords and tokens as
  # TF_VAR_* and GOOGLE_CREDENTIALS, and for git an installation token the GitHub App mints for each clone, fetch or push
  # (GITHUB-APP-REPLACES-TOKEN), narrowed to the infrastructure repository and to Contents, read only, or Contents and
  # Pull requests, read and write, for a push, as an HTTP header; all in the tools' environment, never on a command
  # line, and masked in the log. Where they go is not git's to say (review R76-2): the vSphere server and user are
  # given as -var after every var file, a committed value for any credential-bound variable fails the run, and the
  # host's certificate is checked before Terraform talks to it (R76-1): against the integration's pin, or the system's
  # CAs, never skipped. Constants are read through self.class, so a job (or a spec) can set its own.
  #
  # A run may plan more than one root (a tenant's first change: the host root, then the network project, ADR 0021). The
  # run opens every integration its roots need, but each root's Terraform gets only its own in its environment and -var
  # destinations (terraform_env, destination_vars), and each root runs in a directory of its own
  # (ChangeRequestWork#root_workspaces), so neither root's tree holds the other's saved plan. Both run as the worker's one
  # user, so this isn't isolation from code that sets out to read across: what runs is main's, reviewed before the
  # merge, and that trust remains the boundary (NFR-1).
  module TerraformWork
    extend ActiveSupport::Concern

    GIT_TIMEOUT = 5.minutes
    TERRAFORM_TIMEOUT = 30.minutes
    NEEDED = %w[github_app vsphere cloudflare state_bucket].freeze
    # The network project (ADR 0016): OPNsense's credential instead of vSphere's and Cloudflare's.
    NETWORK_NEEDED = %w[github_app opnsense state_bucket].freeze
    # The host root (ADR 0021): the ESXi host networking account instead of the VM account, and no Cloudflare.
    HOST_NEEDED = %w[github_app vsphere_network state_bucket].freeze
    # Variables only the worker may set. A committed value for any of them would steer a credential elsewhere.
    BOUND_VARIABLES = %w[vsphere_server vsphere_user vsphere_password vsphere_allow_unverified_ssl cloudflare_api_token
                         opnsense_url opnsense_api_key opnsense_api_secret].freeze
    WORKSPACES = -> { Rails.root.join("storage/runs") }
    PLUGIN_CACHE = -> { Rails.root.join("storage/terraform-plugins") }
    # Each provider's package as its registry gave it, so that init needs no registry (Runs::TerraformProviders).
    PROVIDER_PACKAGES = -> { Rails.root.join("storage/terraform-providers") }
    SHA = /\A[0-9a-f]{40}\z/

    class_methods do
      # When the worker starts: removes the workspaces of runs that have ended, which a KILL or crash left with plan
      # files that hold credentials (review R76-4). A run another worker is still running keeps its own.
      def sweep_workspaces!
        root = self::WORKSPACES.()
        return 0 unless root.directory?

        dirs = root.children.select(&:directory?)
        live = Run.where(id: dirs.map { _1.basename.to_s }.grep(/\A\d+\z/), state: %w[queued running]).pluck(:id).map(&:to_s)
        dirs.reject { live.include?(_1.basename.to_s) }.each { FileUtils.rm_rf(_1) }.size
      end
    end

    def secrets_for(run)
      @roots = roots_for(run)
      open_integrations!
      providers = @roots.map do |key|
        if Tenants::Roots.network?(key)
          Integrations::Checks::Opnsense.secrets(@credentials["opnsense"], "opnsense_api_key") # key and secret apart too (R128-6)
        elsif Tenants::Roots.host?(key)
          { "vsphere_network_password" => @credentials["vsphere_network"] }
        else
          { "vsphere_password" => @credentials["vsphere"], "cloudflare_api_token" => @credentials["cloudflare"] }
        end
      end
      github_secrets.merge(*providers)
        .merge(Integrations::Checks::StateBucket.secrets(@credentials["state_bucket"], "state_bucket_key"))
    end

    private

    # The Terraform roots (keys) the run plans: its own. A change's run plans the change's (ChangeRequestWork).
    def roots_for(run) = [ run.root ]

    # The integrations a root needs: the network project OPNsense's, the host root the ESXi host networking account, and
    # a tenant's root vSphere's and Cloudflare's.
    def needed_for(key)
      return self.class::NETWORK_NEEDED if Tenants::Roots.network?(key)
      return self.class::HOST_NEEDED if Tenants::Roots.host?(key)

      self.class::NEEDED
    end

    # The integrations the job needs, set up and opened: @integrations, @credentials, and the GitHub App's client, which
    # mints each use's token (masked in the run's log before it is used). Its roots' (@roots), or the job's own NEEDED
    # when it plans no root (Ansible, an image build).
    def open_integrations!
      needed = @roots ? @roots.flat_map { needed_for(_1) }.uniq : self.class::NEEDED
      @integrations = needed.index_with { Integration.for(_1) }
      missing = @integrations.reject { |_, integration| integration.set_up? }.values.map(&:label)
      raise Runs::Failure.new("error", "#{missing.to_sentence} #{missing.one? ? 'is' : 'are'} not set up in Settings, Integrations") if missing.any?

      @credentials = @integrations.transform_values(&:credential)
      @github_app = Integrations::GithubApp.new(settings: @integrations["github_app"].settings, key: @credentials["github_app"], beat: -> { @run.beat! },
                                                on_token: ->(token) { @run_log.add_secret("github_app_token", token) })
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    # A fresh workspace for the run, removed with everything in it when the block ends.
    def in_workspace(run)
      workspace = self.class::WORKSPACES.().join(run.id.to_s)
      FileUtils.rm_rf(workspace)
      FileUtils.mkdir_p([ workspace.join("home"), self.class::PLUGIN_CACHE.() ])
      # Terraform reads no CLI configuration from the repository or anywhere else (review R76-7). terraform_init says in it
      # where the providers come from.
      workspace.join("terraformrc").write("")
      yield workspace
    ensure
      FileUtils.rm_rf(workspace) if workspace
    end

    # The GitHub App's private key, masked line by line.
    def github_secrets = Integrations::Checks::GithubApp.secrets(@credentials["github_app"], "github_app_key")

    def repository = @integrations["github_app"].settings.fetch("repository")

    def github = Integrations::Github.new(repository:, app: @github_app, beat: -> { @run.beat! })

    def base_env(workspace)
      { "HOME" => workspace.join("home").to_s, "GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => "/dev/null" }
    end

    # One git command that reaches the repository (a clone, fetch or push: push: true), with a token minted for it alone,
    # as git sends it (base64 with its user name, masked as sent), and revoked once the command is over.
    def remote_git(log, workspace, args, chdir:, push: false, **)
      token = @github_app.repository_token(repository, push ? Integrations::GithubApp::PUSH : Integrations::GithubApp::CLONE)
      auth = Base64.strict_encode64("x-access-token:#{token}")
      @run_log.add_secret("github_header", auth)
      env = base_env(workspace).merge("GIT_TERMINAL_PROMPT" => "0", "GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "http.https://github.com/.extraheader",
                                      "GIT_CONFIG_VALUE_0" => "AUTHORIZATION: basic #{auth}")
      git(log).run(args, env:, chdir:, **)
    ensure
      @github_app.revoke(token) if token
    end

    def git(log) = command(log, timeout: self.class::GIT_TIMEOUT)

    # Clones main (depth: how much history; nil for all of it) into workspace/repo. Returns its commit.
    # The clone's ansible/ tree, by its git object id: what a services change's approval binds to beside its file
    # (ServicesPlan), and a request's with a services file at its merge (SERVICES-MARKETPLACE).
    def ansible_tree(log, workspace)
      out = workspace.join("ansible-tree")
      git(log).run([ "git", "rev-parse", "--verify", "HEAD:ansible" ], env: base_env(workspace), chdir: workspace.join("repo").to_s, stdout_to: out.to_s)
      tree = out.read.strip
      raise Runs::Failure.new("error", "git gave no tree for ansible/") unless tree.match?(TerraformWork::SHA)

      tree
    end

    def clone(log, workspace, depth: 1)
      remote_git(log, workspace, [ "git", "clone", *([ "--depth", depth.to_s ] if depth), "--branch", "main", "--single-branch",
                                     "https://github.com/#{repository}.git", "repo" ], chdir: workspace.to_s)
      rev_parse(log, workspace, "HEAD")
    end

    # A commit id from git, or Runs::Failure.
    def rev_parse(log, workspace, revision)
      out = workspace.join("rev")
      git(log).run([ "git", "rev-parse", "--verify", "#{revision}^{commit}" ], env: base_env(workspace), chdir: workspace.join("repo").to_s, stdout_to: out.to_s)
      sha = out.read.strip
      raise Runs::Failure.new("error", "git gave no commit for #{revision}") unless sha.match?(SHA)

      sha
    end

    # The root's folder in the clone, from its key (Tenants::Roots.path): a legacy tenant's tf-config/projects/<name>, a
    # new tenant's tf-config/tenants/<name>, or a system root's.
    def root_dir(workspace, key)
      path = Tenants::Roots.path(key)
      root = workspace.join("repo", path)
      raise Runs::Failure.new("error", "the repository has no root #{Tenants::Roots.label(key)} (#{path})") unless root.directory?

      root
    end

    # The key of a root folder in the clone: the inverse of root_dir.
    def root_key(workspace, root) = Tenants::Roots.key_at(root.relative_path_from(workspace.join("repo")).to_s)

    # A committed value for a credential-bound variable fails the run before any credential is used.
    def refuse_bound_values!(workspace, root)
      files = [ workspace.join("repo/tf-config/shared.tfvars"), workspace.join("repo", Generated::PersonalKeysFile::PATH), workspace.join("repo", Generated::TenantsFile::PATH), *root.glob("*.tfvars"), *root.glob("*.tfvars.json") ].select(&:file?)
      pattern = /^\s*"?(#{self.class::BOUND_VARIABLES.join('|')})"?\s*[=:]/
      found = files.filter_map { |file| (name = file.read[pattern, 1]) && "#{name} in #{file.relative_path_from(workspace.join('repo'))}" }
      return if found.empty?

      raise Runs::Failure.new("error", "#{found.to_sentence} is set in git: credentials and where they go come from Settings, Integrations (ADR 0012)")
    end

    # Terraform's environment for one root (its key), with that root's credential and no other's. nil: a VM root (an
    # image build's test boot).
    def terraform_env(workspace, key = nil)
      provider = if Tenants::Roots.network?(key) then opnsense_env(workspace)
      elsif Tenants::Roots.host?(key) then host_env(workspace)
      else vm_env(workspace)
      end
      state_env(workspace).merge(provider)
    end

    # Terraform's environment with the state bucket's key alone, no provider's credential: enough to init a root and
    # read its state (a tenant's deletion, Runs::ProposeJob).
    def state_env(workspace)
      base_env(workspace).merge(
        "TF_IN_AUTOMATION" => "1", "TF_INPUT" => "0", "CHECKPOINT_DISABLE" => "1", "TF_PLUGIN_CACHE_DIR" => self.class::PLUGIN_CACHE.().to_s,
        "TF_CLI_CONFIG_FILE" => workspace.join("terraformrc").to_s, "GOOGLE_CREDENTIALS" => @credentials["state_bucket"]
      )
    end

    def vm_env(workspace)
      { "TF_VAR_vsphere_password" => @credentials["vsphere"], "TF_VAR_cloudflare_api_token" => @credentials["cloudflare"] }
        .merge(trust_vsphere(workspace, @integrations["vsphere"].settings))
    end

    # The host root's account, op-works-net (ADR 0021): its password, and the same certificate check as the VM account's.
    def host_env(workspace)
      { "TF_VAR_vsphere_password" => @credentials["vsphere_network"] }.merge(trust_vsphere(workspace, @integrations["vsphere_network"].settings))
    end

    # The key and the secret apart, as the provider takes them (ADR 0016).
    def opnsense_env(workspace)
      key, secret = @credentials["opnsense"].to_s.split(":", 2)
      { "TF_VAR_opnsense_api_key" => key, "TF_VAR_opnsense_api_secret" => secret }.merge(trust_opnsense(workspace, @integrations["opnsense"].settings))
    end

    # Where the credentials go, after every var file (review R76-2): only a tenant's root declares vSphere's, and an
    # undeclared -var is an error (review R128-8).
    def destination_vars(key)
      return [ "-var=opnsense_url=#{@integrations['opnsense'].settings.fetch('url')}" ] if Tenants::Roots.network?(key)

      vsphere = @integrations[Tenants::Roots.host?(key) ? "vsphere_network" : "vsphere"].settings
      [ "-var=vsphere_server=#{vsphere.fetch('server')}", "-var=vsphere_user=#{vsphere.fetch('user')}", "-var=vsphere_allow_unverified_ssl=false" ]
    end

    # The console's public key (Runs::ConsoleKey), for every plan of a root whose instances take the list: one merged but not
    # made yet is in the plans of every other change there, and each must make it the same. An instance that exists ignores
    # it (modules/vm).
    def console_key_vars(log, workspace, root)
      key = root_key(workspace, root)
      return [] if Tenants::Roots.network?(key) || Tenants::Roots.host?(key) # which have no instances, though they declare it
      return [] unless root.glob("*.tf").any? { _1.file? && _1.read.match?(/^variable "#{Runs::ConsoleKey::VARIABLE}"/) }

      deploy = tenant_key(workspace, key)
      console_key(log)&.arguments(var_files(workspace, root).map { _1.delete_prefix("-var-file=") }, deploy: deploy && "#{deploy} #{key}-deploy-key").to_a
    end

    # The tenant's deploy key in the checkout, for a change that was made while a key was a tenant's and still gives it to its instance
    # (ChangeRequest#gives_tenant_key?), or nil for every other: an instance's own is in a file its instance file reads (InstanceKey).
    def tenant_key(workspace, key)
      Generated::DeployKeyFile.read(workspace.join("repo"), key) if @gives_tenant_key && Tenants::Roots::NAME.match?(key.to_s)
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was planned")
    end

    # nil when Instance access isn't set up or can't be read: nothing is made then (ChangeRequestWork#refuse_keyless!), and a
    # plan that makes nothing goes on.
    def console_key(log)
      return @console_key if defined?(@console_key)

      @console_key = nil
      access = Integration.for("vm_access")
      return unless access.set_up?

      private_key = access.credential
      Integrations::Checks::VmAccess.secrets(private_key, "vm_access_key").each { |name, value| log.add_secret(name, value) }
      @console_key = Runs::ConsoleKey.new(private_key)
    rescue CredentialBox::Unreadable, CredentialBox::NoKey, Runs::Failure
      log.console("The Instance access key can't be read, so no instance can be made: test it in Settings, Integrations.")
      nil
    end

    def terraform_tool(log) = command(log, timeout: self.class::TERRAFORM_TIMEOUT)

    # init, then plan to root/plan.tfplan. lock: false for a read-only plan, which must not wait on an apply's state lock.
    # Returns the parsed plan.
    # target: what to plan alone (-target), one address or several: a move's DNS record (Runs::ApplyJob), or sign-ins' modules.
    # record_settings: the checkout is main's head (a plan of main, or of the merged commit), whose network project's
    # tenant settings the Network tabs show (NetworkSetting, ACCESS-V3); never a pull request's head, which may stand on an
    # older main or hold unmerged values. Also on for every plan inside on_main.
    def terraform_plan(log, workspace, root, lock: false, target: nil, record_settings: @record_settings)
      key = root_key(workspace, root)
      env = terraform_env(workspace, key).merge(access_env(log, workspace, root))
      tool = terraform_tool(log)
      terraform_init(log, root, env)
      status = tool.run([ "terraform", "plan", "-input=false", "-no-color", (lock ? "-lock-timeout=5m" : "-lock=false"), "-detailed-exitcode", "-out=plan.tfplan",
                          *Array(target).map { "-target=#{_1}" }, *var_files(workspace, root), *console_key_vars(log, workspace, root), *destination_vars(key) ],
                        env:, chdir: root.to_s, allow_failure: true)
      raise Runs::Failure.new("exit_status", "terraform plan exited with status #{status}", exit_status: status) unless [ 0, 2 ].include?(status)

      json = workspace.join("plan.json")
      tool.run(%w[terraform show -json -no-color plan.tfplan], env:, chdir: root.to_s, stdout_to: json.to_s)
      text = json.read
      json.delete # it holds every variable in clear: gone as soon as it is read
      Runs::TerraformPlan.parse(text).tap do |plan|
        # The network project's tenant settings, for the Network tabs' built-in rows (ACCESS-V3): the web app has no checkout.
        NetworkSetting.record!(plan, run: @run) if record_settings && key == Tenants::Roots::NETWORK
      end
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "terraform show gave no JSON plan")
    end

    # Cloudflare Access's values for a root with access-control files (CLOUDFLARE-ACCESS-SERVICE, ADR 0025 points 2 and
    # 4): the allow lists its files name, from the console (an access_list change's plans put its new addresses in
    # place, @access_list_override), as one sensitive variable, and the One-time PIN login method's ID, looked up with
    # the Cloudflare integration's token in the account shared.tfvars names. Every address is masked in the log too, so
    # nothing Terraform prints can show one. Refused, before Terraform runs, for a list the console hasn't got or that
    # is empty, an account not set, or no One-time PIN login method. Nothing for any other root.
    def access_env(log, workspace, root)
      files = root.glob("access_control_*.tf").select { _1.file? && !_1.symlink? }
      return {} if files.empty?

      names = files.flat_map { _1.read.scan(/\ballow\s*=\s*"([a-z][a-z0-9-]{0,39})"/).flatten }.uniq.sort
      lists = AccessAllowList.addresses_for(names, override: @access_list_override.to_h)
      empty = names.reject { lists[_1].present? }
      if empty.any?
        raise Runs::Failure.new("refused", "#{Tenants::Roots.label(root_key(workspace, root))} uses allow #{'list'.pluralize(empty.size)} #{empty.to_sentence}, which " \
                                           "#{empty.one? ? 'has' : 'have'} no addresses in the console: an empty list lets no one in. Nothing was planned")
      end

      refuse_unfinished_saves!(workspace, root, names)
      lists.values.flatten.each { log.add_secret("allow list address", _1) }
      { "TF_VAR_access_allow_lists" => lists.slice(*names).to_json, "TF_VAR_access_otp_idp_id" => access_otp_idp_id(workspace) }
    end

    # A list whose save didn't finish applying (ChangeRequest.unfinished_saves): some root may have its new addresses, so
    # planning another with the console's old ones would take them back unseen. Refused, but for that save's own plans
    # (or a newer save's), which pass the list's new addresses.
    def refuse_unfinished_saves!(workspace, root, names)
      stuck = ChangeRequest.unfinished_saves.slice(*names).except(*@access_list_override.to_h.keys)
      return if stuck.empty?

      name, change = stuck.first
      raise Runs::Failure.new("refused", "allow list #{name}'s save, change ##{change.id}, didn't finish applying: Plan again on change ##{change.id} and approve it, or save the list again, " \
                                         "before #{Tenants::Roots.label(root_key(workspace, root))} is planned. Nothing was planned")
    end

    # The account's One-time PIN login method's ID, looked up once per run (ADR 0025 point 4): never asked, never created.
    def access_otp_idp_id(workspace)
      @access_otp_idp_id ||= access_read { cloudflare_access(workspace).otp_idp_id } ||
                             raise(Runs::Failure.new("refused", "Add One-time PIN under #{Integrations::CloudflareAccess::LOGIN_METHODS} first: the Cloudflare account has no One-time PIN login method"))
    end

    # The Access reads, in the account tf-config/shared.tfvars names (cloudflare_account_id, ADR 0012).
    def cloudflare_access(workspace)
      @cloudflare_access ||= begin
        shared = workspace.join("repo/tf-config/shared.tfvars")
        account = shared.file? ? shared.read[/^\s*cloudflare_account_id\s*=\s*"([0-9a-f]{32})"/, 1] : nil
        raise Runs::Failure.new("refused", "Set cloudflare_account_id in tf-config/shared.tfvars (the account the Cloudflare integration's test names) first") unless account

        Integrations::CloudflareAccess.new(token: @credentials["cloudflare"], account_id: account, beat: -> { @run.beat! })
      end
    end

    def access_read
      yield
    rescue Integrations::CloudflareAccess::Refused, Integrations::Http::Unreachable => e
      refused = e.is_a?(Integrations::CloudflareAccess::Refused) && e.permission?
      raise Runs::Failure.new("error", "Cloudflare #{refused ? 'refused' : "didn't answer"} an Access read (#{e.message}): test the Cloudflare integration in Settings, Integrations")
    end

    # Plans made inside the block are of main's head: they record the network project's tenant settings.
    def on_main
      @record_settings = true
      yield
    ensure
      @record_settings = false
    end

    # The addresses in a root's state, as terraform state list gives them (to a file, read and removed), managed resources
    # only: a data source changes nothing in vSphere or Cloudflare. Only the state bucket's key goes to Terraform.
    def state_list(log, workspace, root)
      env = state_env(workspace)
      tool = terraform_tool(log)
      terraform_init(log, root, env)
      out = workspace.join("state_list")
      tool.run(%w[terraform state list], env:, chdir: root.to_s, stdout_to: out.to_s)
      text = out.read
      out.delete
      text.lines(chomp: true).map(&:strip).reject { _1.empty? || _1.match?(/(?:\A|\.)data\./) }
    end

    # The state's resources, data sources included (terraform state pull to a file, read and removed), with the state
    # bucket's key alone: it may hold secrets, so nothing of it is logged.
    def pulled_state(log, workspace, root)
      env = state_env(workspace)
      tool = terraform_tool(log)
      terraform_init(log, root, env)
      out = workspace.join("state.json")
      tool.run(%w[terraform state pull], env:, chdir: root.to_s, stdout_to: out.to_s)
      text = out.read
      out.delete
      text.strip.empty? ? [] : JSON.parse(text).fetch("resources", [])
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "terraform state pull gave no JSON state")
    end

    # The managed resources in a root's state (terraform state pull, as JSON to a file of its own, read and removed):
    # their addresses. Only the state bucket's key goes to Terraform, no provider's credential, and nothing of the state
    # is logged: it may hold secrets. The root is initialised for the bucket the state bucket integration names and its
    # tenant's own prefix (-reconfigure -backend-config), never for whatever its backend.tf says, so a backend pointed
    # elsewhere can't make a state read empty (review of #250). No state object at all is an empty state. Anything but a
    # version 4 state with a list of resources (a state edited by hand, say) is refused rather than read as empty
    # (LEGACY-TENANT-DELETE).
    def state_resources(log, workspace, root, prefix:)
      env = state_env(workspace)
      tool = terraform_tool(log)
      terraform_init(log, root, env, "-reconfigure", *backend_config(prefix))
      out = workspace.join("state.json")
      tool.run(%w[terraform state pull], env:, chdir: root.to_s, stdout_to: out.to_s)
      text = out.read
      out.delete
      return [] if text.strip.empty?

      state = JSON.parse(text)
      unless state.is_a?(Hash) && state["version"] == 4 && state["resources"].is_a?(Array) && state["resources"].all?(Hash)
        raise Runs::Failure.new("error", "terraform state pull gave a state the console can't read (not version 4 with a list of resources): nothing was read as empty")
      end

      state["resources"].reject { _1["mode"] == "data" }.map { [ _1["module"], "#{_1['type']}.#{_1['name']}" ].compact.join(".") }.uniq
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "terraform state pull gave no JSON state")
    end

    def state_bucket = @integrations["state_bucket"].settings.fetch("bucket")

    def backend_config(prefix) = [ "-backend-config=bucket=#{state_bucket}", "-backend-config=prefix=#{prefix}" ]

    # Why a root's backend.tf isn't the state bucket's gcs backend at prefix, or nil (review of #250): exactly one backend,
    # gcs, whose prefix is the tenant's own and whose bucket, if it names one, is the integration's.
    def backend_refusal(root, prefix:)
      file = root.join("backend.tf")
      text = file.file? && !file.symlink? ? file.read : ""
      block = text[/^\s*backend\s+"gcs"\s*\{([^}]*)\}/m, 1]
      prefixes = block.to_s.scan(/^\s*prefix\s*=\s*"([^"]*)"/).flatten
      buckets = block.to_s.scan(/^\s*bucket\s*=\s*"([^"]*)"/).flatten
      return nil if text.scan(/^\s*backend\s+"/).size == 1 && block && prefixes == [ prefix ] && [ [], [ state_bucket ] ].include?(buckets)

      "backend.tf isn't the state bucket's gcs backend at prefix #{prefix} (bucket #{state_bucket})"
    end

    # A copy of the checkout with a home of its own, for reading a root's state or planning it without leaving
    # Terraform's files in the tree a commit is made from, or in the run's own plan's.
    def scratch(workspace)
      dir = workspace.join("scratch")
      FileUtils.rm_rf(dir)
      FileUtils.mkdir_p(dir.join("home"))
      dir.join("terraformrc").write("")
      FileUtils.cp_r(workspace.join("repo"), dir.join("repo"))
      dir
    end

    # A tree's id from git (<commit>:<path>), or nil when the commit or the path isn't there.
    def tree_id(log, workspace, revision)
      out = workspace.join("tree")
      status = git(log).run([ "git", "rev-parse", "--verify", "--quiet", revision ], env: base_env(workspace), chdir: workspace.join("repo").to_s, stdout_to: out.to_s, allow_failure: true)
      sha = out.read.strip
      status.zero? && sha.match?(SHA) ? sha : nil
    end

    # What a root folder holds, for a legacy tenant's Delete card (LEGACY-TENANT-DELETE): its files' names, and the
    # tenants whose port group its providers.tf passes (var.tenants["<name>"], ADR 0023 point 1's exception).
    def root_contents(root)
      providers = root.join("providers.tf")
      text = providers.file? && !providers.symlink? ? providers.read : ""
      { root_files: root.children.map { _1.basename.to_s }.sort, root_port_groups: text.scan(/var\.tenants\[\s*"([a-z][a-z0-9-]{0,23})"\s*\]/).flatten.uniq.sort }
    end

    # Applies root/plan.tfplan, the saved plan, exactly as planned, holding Terraform's state lock.
    def terraform_apply(log, workspace, root)
      terraform_tool(log).run(%w[terraform apply -input=false -no-color -lock-timeout=5m -auto-approve plan.tfplan], env: terraform_env(workspace, root_key(workspace, root)), chdir: root.to_s)
    end

    # Shared values first, then the tenants file for the roots that read it (ADR 0021: the host and network roots make
    # tenants from it, and a new tenant's root finds its port group in it; a legacy root only while it still declares the
    # tenants variable, the exception of ADR 0023 point 1, as tf-config/bin/tf has it), then the root's own again so they
    # win (review R76-2). The worker's -var flags come after. The fleet agent version file went on 2026-12-17 (owner).
    # Never without the list of who may sign in, as the console wrote it (Generated::PersonalKeysFile): an instance would be made that
    # the owner can't get into.
    def var_files(workspace, root)
      Generated::PersonalKeysFile.check!(workspace.join("repo"))
      key = root_key(workspace, root).to_s
      reads = Tenants::Roots.reads_tenants?(key) || Tenants::Roots.declares_tenants?(root.join("variables.tf"))
      tenants = workspace.join("repo", Generated::TenantsFile::PATH) if reads
      [ workspace.join("repo/tf-config/shared.tfvars"), workspace.join("repo", Generated::PersonalKeysFile::PATH), tenants, root.join("terraform.auto.tfvars") ]
        .compact.select(&:file?).map { "-var-file=#{_1}" }
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was planned")
    end

    # The keys that main lists for a root's instances, without any the console had before.
    def listed_keys(workspace, root) = SshKey.without_earlier(ConsoleKey.listed(var_files(workspace, root).map { _1.delete_prefix("-var-file=") }))

    # What a run says of a key that main lists and nobody added in this console, or nil: someone may have put it there (SSH-KEYS).
    def stranger_among(lines)
      line = SshKey.unknown(lines) or return
      "main lists a key that nobody added in this console (#{line.split(' ', 3)[2].to_s.first(64).presence || 'unnamed'}): look at it in Settings, SSH keys"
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

    # OPNsense's certificate, checked against the pin here, before Terraform sends it the key (ADR 0016), as vSphere's is.
    # SSL_CERT_FILE adds the pinned certificate to what Terraform trusts; it doesn't remove the system's CAs, so this
    # check is what enforces the pin (review R129-2). Terraform's TLS also checks the name, against the certificate's
    # subjectAltName only, never its CN: a pinned certificate must name the address's host there. OPNsense's own
    # self-signed one often names OPNsense.localdomain, and the run says so before sending anything (R128-7, R129-1).
    def trust_opnsense(workspace, opnsense)
      pin = opnsense["certificate_sha256"]
      return {} unless pin

      uri = URI.parse(opnsense.fetch("url"))
      certificate = Integrations::Http.peer_certificate(uri.hostname, uri.port)
      presented = Integrations::Http.fingerprint(certificate)
      unless ActiveSupport::SecurityUtils.secure_compare(presented, pin)
        raise Runs::Failure.new("error", "#{uri.hostname}'s certificate (SHA-256 #{presented}) isn't the pinned one: nothing was sent")
      end
      names = subject_alt_names(certificate)
      unless names_host?(names, uri.hostname)
        raise Runs::Failure.new("error", "OPNsense's certificate doesn't name #{uri.hostname} in its subjectAltName (#{names.join(', ').presence || 'it has none'}): " \
                                         "use a name it lists in the integration's address, or give OPNsense a certificate for #{uri.hostname}")
      end

      trusted = workspace.join("opnsense.pem")
      trusted.write(certificate.to_pem)
      { "SSL_CERT_FILE" => trusted.to_s }
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", e.message)
    end

    # "DNS:name" and "IP Address:addr" entries of the certificate's subjectAltName.
    def subject_alt_names(certificate)
      extension = certificate.extensions.find { _1.oid == "subjectAltName" }
      extension ? extension.value.split(/,\s*/) : []
    end

    # As Go matches a host: an IP host against IP entries, a name against DNS entries, a wildcard for one leftmost label.
    def names_host?(names, host)
      entries = ->(prefix) { names.filter_map { _1.delete_prefix(prefix) if _1.start_with?(prefix) } }
      address = ip(host)
      return entries.("IP Address:").any? { ip(_1) == address } if address

      host = host.downcase.chomp(".")
      entries.("DNS:").map { _1.downcase.chomp(".") }.any? do |name|
        name == host || (name.start_with?("*.") && host.count(".") == name.count(".") && host.end_with?(name.delete_prefix("*")))
      end
    end

    def ip(value)
      IPAddr.new(value)
    rescue IPAddr::Error
      nil
    end

    # terraform init in a root, with the providers this worker has (Runs::TerraformProviders): the registry is asked only for
    # one it doesn't. locks: it adds a provider to the lock file.
    def terraform_init(log, root, env, *options, locks: false)
      tool = terraform_tool(log)
      with_plugin_cache do
        env = Runs::TerraformProviders.new(root:, env:, packages: self.class::PROVIDER_PACKAGES.()).prepare(run: tool.method(:run), say: log.method(:console), locks:)
        tool.run([ "terraform", "init", "-input=false", "-no-color", *options ], env:, chdir: root.to_s)
      end
    end

    # One terraform init at a time writes the shared plugin cache, which Terraform doesn't make safe for concurrent use
    # (review R76-5). A file lock, so it holds across the workers of an overlapping deploy, which share the volume.
    # A run that waits says it is alive: behind a fetch, longer than Runs::STALE_AFTER would end it as interrupted.
    PLUGIN_CACHE_POLL = 2
    def with_plugin_cache(&)
      File.open(self.class::PLUGIN_CACHE.().join(".lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        until lock.flock(File::LOCK_EX | File::LOCK_NB)
          raise Runs::Ended unless @run.beat!

          sleep(self.class::PLUGIN_CACHE_POLL)
        end
        yield
      end
    end
  end
end
