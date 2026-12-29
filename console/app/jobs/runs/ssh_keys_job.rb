module Runs
  # Puts the keys main lists, the console's own and the instance's own deploy key (InstanceKey) on each of the tenant's instances that
  # isn't known to have its deploy key (SSH-KEYS; ansible/ssh_keys.yml), one after another. In the same write the
  # deploy keys that main says were taken off that instance (Generated::OldKeysFile) go, so it is never without both. It takes off nothing else.
  #
  # On each it plays twice. The first sets an undo on the instance, then changes the keys. The second signs in by a connection of its
  # own, with the console's key alone, and calls the undo off: an open connection proves nothing about the file. When it can't,
  # the instance puts its old file back by itself, within 2 minutes or when it next starts.
  #
  # One that is off is left for later, and one that fails doesn't stop the others: each keeps why (Instance#ssh_keys_note), and
  # Runs.put_owed_keys! tries them again. Only a key that was approved, and only while main has that very key for the instance.
  class SshKeysJob < RunJob
    include TerraformWork
    include SshKeysReport

    job_type "ssh_keys"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    # The change that approved it, whose step this is.
    parameter :change_request, :change_request, state: %w[applied], optional: true
    limits_concurrency to: 1, key: ->(run_id) { "ssh_keys:#{Run.find(run_id).parameters['tenant']}" }, group: "ssh_keys", duration: 4.hours

    TOKEN = /\A\h{32}\z/
    UNDONE = "The console couldn't sign in to %s again, so it puts its old keys back by itself within 2 minutes".freeze
    OFF = "It's off".freeze

    def execute(run, log)
      tenant = run.parameters.fetch("tenant")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        off, on = InstanceKey.owed(tenant).partition { _1.power_state == "off" }
        off.each { _1.update_columns(ssh_keys_note: OFF) }
        done, failed = on.partition { put(_1, log, workspace) }
        said = summary(done, off, failed)
        run.update_columns(summary: said)
        raise Runs::Failure.new("check_failed", said) if failed.any?

        log.console(said)
      end
    end

    private

    # The instance's deploy key, asked again right before it goes on: the run may be long. On main it is in its own file, or in that of the
    # tenant it was made for, which the instance may have left since.
    def approved_key!(instance, workspace)
      key = Instance.current.find_by(id: instance.id)&.deploy_key
      repo = workspace.join("repo")
      return none_on_main!(instance, repo) if key.nil? && instance.deploy_key.nil?
      raise Runs::Failure.new("refused", "#{instance.name}'s deploy key was changed while the run was under way") unless key && instance.deploy_key && key["fingerprint"] == instance.deploy_key["fingerprint"] && !key["stranger"]

      main = Generated::InstanceKeyFile.read(repo, instance.tenant, instance.name) || SshKey.where(kind: "deploy", fingerprint: key["fingerprint"]).pick(:tenant)&.then { Generated::DeployKeyFile.read(repo, _1) }
      raise Runs::Failure.new("refused", "main has #{main ? 'another' : 'no'} deploy key for #{instance.name}") unless main == key["public_key"]

      key
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", e.message)
    end

    # One whose key was removed gets none, so main mustn't have one for it.
    def none_on_main!(instance, repo)
      raise Runs::Failure.new("refused", "main has a deploy key for #{instance.name}") if Generated::InstanceKeyFile.read(repo, instance.tenant, instance.name)
    end

    # As a new instance's first boot has them: what main lists, then the console's own and the instance's.
    def wanted_keys(instance, workspace, key)
      console = Integrations::Checks::VmAccess.public_key(@credentials.fetch("vm_access")) or raise Runs::Failure.new("refused", "the Instance access key can't be read: test it in Settings, Integrations")
      listed = ConsoleKey.listed(var_files(workspace, root_dir(workspace, instance.tenant)).map { _1.delete_prefix("-var-file=") })
      @console_fingerprint = Integrations::InstanceAccess.fingerprint(console)
      [ *listed, "#{console.split(' ').first(2).join(' ')} #{ConsoleKey::COMMENT}", ("#{key['public_key']} #{instance.name}-deploy-key" if key) ].compact.uniq { _1.split(" ").first(2) }
    end

    # The fingerprints of those that go: never one that belongs there.
    def old_keys(instance, workspace, wanted)
      Generated::OldKeysFile.read(workspace.join("repo"), instance.tenant, instance.name).pluck("fingerprint") - wanted.map { Integrations::InstanceAccess.fingerprint(_1) }
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", e.message)
    end

    # Whether the instance has them now.
    def put(instance, log, workspace)
      name = instance.name
      key = approved_key!(instance, workspace)
      wanted = wanted_keys(instance, workspace, key)
      old = old_keys(instance, workspace, wanted)
      host = ansible_host(log, workspace, instance.tenant, name)
      found = play!(name, host, log, workspace, failed: "The keys on #{name} weren't changed: read the log", "ssh_keys_user" => @ssh_user, "ssh_keys_wanted" => wanted, "ssh_keys_removed" => old)
      found = keep!(name, host, log, workspace, found["token"].to_s) if found["changed"]
      record!(instance, found["keys"], key, old)
      true
    rescue Runs::Failure => e
      log.console("#{name}: #{e.message}")
      instance.update_columns(ssh_keys_note: e.message.delete_suffix(".").first(300))
      false
    end

    def keep!(name, host, log, workspace, token)
      raise Runs::Failure.new("error", "The play's report isn't the shape ssh_keys.yml prints") unless TOKEN.match?(token)

      @fresh_connection = true
      play!(name, host, log, workspace, failed: nil, "ssh_keys_keep" => token)
    rescue Runs::Failure
      raise Runs::Failure.new("check_failed", format(UNDONE, name))
    ensure
      @fresh_connection = false
    end

    # Every key that opens the instance, as it was read there.
    def record!(instance, found, key, old)
      keys = named(found, console: @console_fingerprint, deploy: key)
      raise Runs::Failure.new("error", "#{instance.name} doesn't report the deploy key it was given") unless key.nil? || keys.any? { _1["kind"] == "deploy" }
      raise Runs::Failure.new("error", "#{instance.name} still reports the deploy key that was taken off") if keys.any? { old.include?(_1["fingerprint"]) }

      instance.update_columns(ssh_keys: keys, ssh_keys_note: nil, ssh_keys_read_at: Time.current, ssh_keys_unread: nil)
    end

    def summary(done, off, failed)
      names = ->(list) { list.map(&:name).to_sentence }
      parts = []
      removed, put = done.partition { _1.deploy_key.nil? }
      parts << "The deploy key is on #{names.(put)} now." if put.any?
      parts << "The deploy key is off #{names.(removed)} now." if removed.any?
      parts << "#{names.(off)} #{off.one? ? "is off: that's done once it's" : "are off: that's done once they're"} back." if off.any?
      parts << "It wasn't changed on #{names.(failed)}: #{failed.map(&:ssh_keys_note).uniq.join('; ')}." if failed.any?
      parts.join(" ").presence || "Every instance had the deploy key already."
    end
  end
end
