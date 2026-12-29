module Runs
  # Signs in with the console's new key alone on each instance that has it (ConsoleKeyRotation), and makes it the console's key once that
  # worked on all: until then the console keeps the old one. It changes nothing on the instances (ansible/ssh_keys.yml, only reading), and
  # the old key isn't given to it, so a sign-in proves the new one. What comes before and after needs no key and is no part of it.
  class ConsoleKeyJob < RunJob
    include TerraformWork
    include SshKeysReport

    job_type "console_key"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    ANSIBLE_TIMEOUT = 10.minutes
    limits_concurrency to: 1, key: "console_key", duration: 4.hours

    REFUSED = "The console couldn't sign in with its new key".freeze

    def secrets_for(run)
      secrets = super
      @rotation = ConsoleKeyRotation.current
      return secrets unless @rotation&.state == "putting"

      @credentials["vm_access"] = @rotation.new_key
      secrets.merge(Integrations::Checks::VmAccess.secrets(@credentials["vm_access"], "new_vm_access_key"))
    rescue CredentialBox::Error
      @rotation.failed!("This worker can't open the new key")
      raise Runs::Failure.new("error", "the new key can't be opened by this worker")
    end

    def execute(run, log)
      return run.update_columns(summary: "No key is being rotated.") unless @rotation&.state == "putting"

      @fresh_connection = true
      signed_in, failed = in_workspace(run) { |workspace| try_all(run, log, workspace) }
      @rotation.confirmed!(signed_in, failed)
      raise Runs::Failure.new("check_failed", failed.map { "#{_1.name}: #{_1.ssh_keys_note}" }.join("; ")) if failed.any?

      said = finish(log)
      run.update_columns(summary: said)
      log.console(said)
    rescue Runs::Ended
      raise
    rescue Runs::Failure => e
      @rotation&.reload&.then { _1.failed!(e.message) if _1.state == "putting" }
      raise
    rescue StandardError
      @rotation.reload.failed!("The run that signs in with the new key stopped on an unexpected error")
      raise
    end

    def perform(_run_id) = super.tap { ConsoleKeyRotation.go_on_later! }

    private

    # Those that have it and are on, those the console signed in to before included: the old key goes by what is true now.
    def try_all(run, log, workspace)
      there = @rotation.instances.select { _1.power_state != "off" && _1.opened_by?(@rotation.new_fingerprint) }
      run.update_columns(commit_sha: clone(log, workspace))
      there.partition { |instance| signs_in?(instance, log, workspace) }
    end

    def signs_in?(instance, log, workspace)
      host = ansible_host(log, workspace, instance.tenant, instance.name)
      found = play!(instance.name, host, log, workspace, failed: REFUSED, "ssh_keys_user" => @ssh_user, "ssh_keys_only_read" => true)
      keys = named(found["keys"], console: @rotation.new_fingerprint, deploy: instance.deploy_key)
      raise Runs::Failure.new("check_failed", "It doesn't report the console's new key") if keys.none? { _1["fingerprint"] == @rotation.new_fingerprint }

      instance.update_columns(ssh_keys: keys, ssh_keys_read_at: Time.current, ssh_keys_unread: nil, ssh_keys_note: nil)
      true
    rescue Runs::Failure => e
      log.console("#{instance.name}: #{e.message}")
      instance.update_columns(ssh_keys_note: e.message.delete_suffix(".").first(300))
      false
    end

    def finish(log)
      left = @rotation.unconfirmed
      if left.any?
        @rotation.update!(note: nil, next_try_at: nil)
        return "The console signed in with its new key where that is. #{left.map(&:name).to_sentence} #{left.one? ? "doesn't" : "don't"} have it yet."
      end
      # An apply that began before main had the new key may be making an instance without it.
      return "The new key works everywhere. The console switches to it once the changes that are being applied are done." if Run.where(job_type: "apply", state: "running", parked_until: nil).exists?

      integration = Integration.for("vm_access")
      @rotation.switch!(results: Integrations::Check.for(integration, credential: @credentials["vm_access"], log:, beat: -> { @run.beat! }).call.results)
      "The console signs in with its new key now. The old one goes once the console's database is backed up."
    end
  end
end
