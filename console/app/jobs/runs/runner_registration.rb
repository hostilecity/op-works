module Runs
  # The GitHub runner's registration (RUNNER-REGISTRATION-SCOPE, FR-4.1; ADR 0003 as amended): what the services apply
  # adds for an instance whose services file lists the runner, or for a change that removes it. Only on the worker,
  # with the GitHub App integration's private key.
  #
  # The worker mints, with an installation token narrowed to the target (Self-hosted runners for an organization, or
  # Administration for one repository), a registration token for each of the count's runners and a removal token for
  # each runner of the target being replaced: the last applied services file's (the change's runner_before), never the
  # instance's. Each is short-lived (an hour), masked in the log first, and reaches the play only through its
  # environment (OP_WORKS_RUNNER_REGISTRATION_TOKEN_<n>, OP_WORKS_RUNNER_REMOVAL_TOKEN_<n>), where no_log tasks give it to
  # config.sh's: never git, a services file, a log, Activity, the database or a command line. A runner the role
  # doesn't register again leaves its token unused, to expire.
  #
  # After a successful apply, any runner of the install's names still registered where it no longer belongs (the old
  # target, or past a smaller count) is deleted through the API, so a failed config.sh remove leaves none behind.
  module RunnerRegistration
    RUNNER = ServiceCatalog::RUNNER
    NOT_READY = "set it up and test it in Settings, Integrations".freeze

    private

    # The GitHub App's private key, opened when the integration is set up, for secrets_for; nothing otherwise, and a run
    # that needs it says why then (runner_app!). Never fails the run by itself: most services runs don't need it.
    def runner_secrets
      integration = Integrations::GithubApp.integration
      return {} unless integration.set_up?

      credential = integration.credential
      @runner_app = Integrations::GithubApp.new(settings: integration.settings, key: credential, beat: -> { @run.beat! },
                                                on_token: ->(token) { mask_runner_token(token) })
      Integrations::Checks::GithubApp.secrets(credential, "github_app_key")
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      @runner_problem = "its saved private key can't be opened by this worker: save it again"
      {}
    rescue Runs::Failure => e
      @runner_problem = e.message
      {}
    end

    def runner_app!
      raise Runs::Failure.new("refused", "The GitHub runner needs the GitHub integration: #{@runner_problem || NOT_READY}") unless @runner_app
    end

    # The runner's inputs in a services file's text, or nil when it doesn't list the runner.
    def runner_inputs(content)
      services = YAML.safe_load(content.to_s)
      inputs = services.is_a?(Hash) ? services[RUNNER] : nil
      inputs.is_a?(Hash) ? inputs : nil
    rescue Psych::Exception
      nil
    end

    # The play's environment for the runner on main (after, its inputs in main's services file) and the one it replaces
    # (before, the change's runner_before): registration tokens for after's runners, removal tokens for before's, or for
    # after's when nothing is replaced (a smaller count, new labels, a rerun). {} when neither lists the runner.
    def runner_env(log, name, after, before)
      return {} unless after || before

      runner_app!
      @run_log = log
      env = {}
      if after
        target = RunnerTarget.parse(after["target"])
        log.console("Minting #{after['runners']} registration #{after['runners'] == 1 ? 'token' : 'tokens'} for #{target.name}.")
        (1..after["runners"].to_i).each { |n| env["OP_WORKS_RUNNER_REGISTRATION_TOKEN_#{n}"] = @runner_app.runner_token(target, :registration) }
      end
      removed = before || after
      target = RunnerTarget.parse(removed["target"])
      count = [ removed["runners"].to_i, after.to_h["runners"].to_i ].max
      log.console("Minting #{count} removal #{count == 1 ? 'token' : 'tokens'} for #{target.name}.")
      (1..count).each { |n| env["OP_WORKS_RUNNER_REMOVAL_TOKEN_#{n}"] = @runner_app.runner_token(target, :remove) }
      env
    end

    # Each token the app's client mints, masked in the run's log before it is used.
    def mask_runner_token(token)
      @runner_tokens = @runner_tokens.to_i + 1
      @run_log.add_secret("github_token_#{@runner_tokens}", token)
    end

    # After a successful apply: the install's runners left registered where they no longer belong, deleted. Before's on
    # its target when the target changed or the runner was removed; past after's count on the same target. Failures are
    # only logged: the apply is done, and the next change sweeps again.
    def sweep_runners(log, name, after, before)
      return unless before

      @run_log = log
      target = RunnerTarget.parse(before["target"])
      names = RunnerTarget.names(name, before["runners"])
      names -= RunnerTarget.names(name, after["runners"]) if after && after["target"] == before["target"]
      return if names.empty?

      deleted = @runner_app.delete_runners(target, names)
      log.console(deleted.any? ? "Deleted #{deleted.to_sentence} from #{target.name}: their removal didn't reach GitHub." : "No runner of #{name}'s is left on #{target.name}.")
    rescue Runs::Failure => e
      log.console("Couldn't check #{target.name} for runners left behind: #{e.message}")
    end
  end
end
