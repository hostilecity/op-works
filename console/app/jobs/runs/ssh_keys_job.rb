module Runs
  # Puts the keys main lists, the console's own and the tenant's deploy key on the tenant's instances that aren't known to have the
  # deploy key (SSH-KEYS; ansible/ssh_keys.yml), one after another. It adds, and takes nothing off.
  #
  # On each it plays twice. The first sets an undo on the instance, then adds the keys. The second signs in by a connection of its
  # own, with the console's key alone, and calls the undo off: an open connection proves nothing about the file. When it can't,
  # the instance puts its old file back by itself, within 2 minutes or when it next starts.
  #
  # One that is off is left for later, and one that fails doesn't stop the others: each keeps why (Instance#ssh_keys_note), and
  # Runs.put_owed_keys! tries them again. Only a key approved for the instances that exist (SshKey#everywhere_at), and only while
  # main has that very key.
  class SshKeysJob < RunJob
    include TerraformWork
    include AnsibleWork

    job_type "ssh_keys"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    # The change that approved it, whose step this is.
    parameter :change_request, :change_request, state: %w[applied], optional: true
    limits_concurrency to: 1, key: ->(run_id) { "ssh_keys:#{Run.find(run_id).parameters['tenant']}" }, duration: 4.hours

    MARKER = "OP_WORKS_SSH_KEYS ".freeze
    TOKEN = /\A\h{32}\z/
    UNDONE = "The console couldn't sign in to %s again, so it puts its old keys back by itself within 2 minutes".freeze
    OFF = "It's off".freeze

    def execute(run, log)
      tenant = run.parameters.fetch("tenant")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        key = approved_key!(tenant, workspace)
        wanted = wanted_keys(tenant, workspace, key)
        off, on = key.missing.partition { _1.power_state == "off" }
        off.each { _1.update_columns(ssh_keys_note: OFF) }
        done, failed = on.partition do |instance|
          still!(key)
          put(instance, wanted, key, log, workspace)
        end
        said = summary(done, off, failed)
        run.update_columns(summary: said)
        raise Runs::Failure.new("check_failed", said) if failed.any?

        log.console(said)
      end
    end

    private

    def approved_key!(tenant, workspace)
      key = SshKey.deploy_of(tenant)
      raise Runs::Failure.new("refused", "#{tenant}'s deploy key isn't approved for its instances: nothing was changed") unless key&.everywhere_at

      main = deploy_key(workspace, tenant)
      return key if main == key.public_key

      raise Runs::Failure.new("refused", "main has #{main ? "another deploy key for #{tenant} than the one approved here" : "no deploy key for #{tenant}"}: nothing was changed")
    end

    # Asked again before each instance: the run may be long, and the key another by now.
    def still!(key)
      return if SshKey.exists?(id: key.id, fingerprint: key.fingerprint, everywhere_at: key.everywhere_at)

      raise Runs::Failure.new("refused", "#{key.tenant}'s deploy key was changed while it was being added: it went on no more instances")
    end

    # As a new instance's first boot has them: what main lists, then the console's own and the tenant's.
    def wanted_keys(tenant, workspace, key)
      console = Integrations::Checks::VmAccess.public_key(@credentials.fetch("vm_access")) or raise Runs::Failure.new("refused", "the Instance access key can't be read: test it in Settings, Integrations")
      listed = ConsoleKey.listed(var_files(workspace, root_dir(workspace, tenant)).map { _1.delete_prefix("-var-file=") })
      @console_fingerprint = Integrations::InstanceAccess.fingerprint(console)
      [ *listed, "#{console.split(' ').first(2).join(' ')} #{ConsoleKey::COMMENT}", "#{key.public_key} #{key.file_name}" ].uniq { _1.split(" ").first(2) }
    end

    # Whether the instance has them now.
    def put(instance, wanted, key, log, workspace)
      name = instance.name
      host = ansible_host(log, workspace, instance.tenant, name)
      found = play!(name, host, log, workspace, "ssh_keys_user" => @ssh_user, "ssh_keys_wanted" => wanted)
      found = keep!(name, host, log, workspace, found["token"].to_s) if found["changed"]
      record!(instance, found["keys"], key)
      true
    rescue Runs::Failure => e
      log.console("#{name}: #{e.message}")
      instance.update_columns(ssh_keys_note: e.message.delete_suffix(".").first(300))
      false
    end

    def keep!(name, host, log, workspace, token)
      raise Runs::Failure.new("error", "The play's report isn't the shape ssh_keys.yml prints") unless TOKEN.match?(token)

      @fresh_connection = true
      play!(name, host, log, workspace, "ssh_keys_keep" => token)
    rescue Runs::Failure
      raise Runs::Failure.new("check_failed", format(UNDONE, name))
    ensure
      @fresh_connection = false
    end

    def play!(name, host, log, workspace, **vars)
      after = @run.log_lines.maximum(:position) || 0
      recap = playbook(log, workspace, host, {}, check: false, file: "ssh_keys.yml", extra_vars: vars)
      refuse_unreached!(name)
      raise Runs::Failure.new("check_failed", "The keys weren't added to #{name}: read the log") unless recap&.finished?

      report(after) or raise Runs::Failure.new("error", "The play's report isn't the shape ssh_keys.yml prints")
    end

    # This play's own report, never an earlier one's: every part of it, or nil. The log cuts a long line, so many keys come in several.
    def report(after)
      parts = play_messages(@run, MARKER, after:).map { JSON.parse(_1.delete_prefix(MARKER)) }
      return unless parts.any? && parts.all? { |part| part.is_a?(Hash) && part["keys"].is_a?(Array) && part["keys"].all? { _1.is_a?(Hash) && _1["fingerprint"].is_a?(String) } }

      parts.first.merge("keys" => parts.flat_map { _1["keys"] }) if parts.map { _1["part"] } == [ *1..parts.first["parts"].to_i ]
    rescue JSON::ParserError
      nil
    end

    # Every key that opens the instance, as it was read there.
    def record!(instance, found, key)
      keys = found.map do |one|
        kind = { @console_fingerprint => "console", key.fingerprint => "deploy" }.fetch(one["fingerprint"], "personal")
        { "name" => { "console" => "Console", "deploy" => key.name }.fetch(kind) { one["comment"].to_s.first(255).presence || "Unnamed" }, "fingerprint" => one["fingerprint"].first(64), "kind" => kind }
      end
      raise Runs::Failure.new("error", "#{instance.name} doesn't report the deploy key it was given") unless keys.any? { _1["kind"] == "deploy" }

      instance.update_columns(ssh_keys: keys, ssh_keys_note: nil)
      SshKey.used!(keys)
    end

    def summary(done, off, failed)
      names = ->(list) { list.map(&:name).to_sentence }
      parts = []
      parts << "The deploy key is on #{names.(done)} now." if done.any?
      parts << "#{names.(off)} #{off.one? ? 'is' : 'are'} off: it goes on once #{off.one? ? "it's" : "they're"} back." if off.any?
      parts << "It isn't on #{names.(failed)}: #{failed.map(&:ssh_keys_note).uniq.join('; ')}." if failed.any?
      parts.join(" ").presence || "Every instance had the deploy key already."
    end
  end
end
