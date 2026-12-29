module Runs
  # Puts the keys main lists, the console's own and the instance's own deploy key (InstanceKey) on each of the tenant's instances that
  # isn't known to have those approved for it (SSH-KEYS; ansible/ssh_keys.yml), one after another. It adds, and takes nothing off.
  #
  # On each it plays twice. The first sets an undo on the instance, then adds the keys. The second signs in by a connection of its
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
    DEPLOY = "the deploy key".freeze

    def execute(run, log)
      tenant = run.parameters.fetch("tenant")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        @everywhere = everywhere!(tenant, workspace)
        owed = owed(tenant)
        off, on = owed.keys.partition { _1.power_state == "off" }
        off.each { _1.update_columns(ssh_keys_note: OFF) }
        done, failed = on.partition { put(_1, log, workspace) }
        said = summary(tenant, owed, done, off, failed)
        run.update_columns(summary: said)
        raise Runs::Failure.new("check_failed", said) if failed.any?

        log.console(said)
      end
    end

    private

    # The keys on every instance that are approved for those that are there, as main has them. A key that main lists and nobody added here
    # goes on no instance, and nothing else does meanwhile.
    def everywhere!(tenant, workspace)
      @main = listed_keys(workspace, root_dir(workspace, tenant))
      stranger_among(@main)&.then { raise Runs::Failure.new("refused", "#{_1}. Nothing was changed") }
      listed = @main.map { _1.split(" ").first(2).join(" ") }
      SshKey.everywhere.select { listed.include?(_1.public_key) }
    end

    # { instance => the names of the keys it waits for }.
    def owed(tenant)
      waits = @everywhere.flat_map { |key| key.missing.select { _1.tenant == tenant }.map { |instance| [ instance, key.name ] } }
      waits += InstanceKey.owed(tenant).map { [ _1, DEPLOY ] }
      waits.group_by(&:first).transform_values { _1.map(&:last) }.sort_by { |instance, _| instance.name }.to_h
    end

    # The instance's deploy key, asked again right before it goes on: the run may be long. On main it is in its own file, or in that of the
    # tenant it was made for, which the instance may have left since.
    def approved_key!(instance, workspace)
      key = Instance.current.find_by(id: instance.id)&.deploy_key
      raise Runs::Failure.new("refused", "#{instance.name}'s deploy key was changed while it was being added") unless key && key["fingerprint"] == instance.deploy_key["fingerprint"] && !key["stranger"]

      repo = workspace.join("repo")
      main = Generated::InstanceKeyFile.read(repo, instance.tenant, instance.name) || SshKey.where(kind: "deploy", fingerprint: key["fingerprint"]).pick(:tenant)&.then { Generated::DeployKeyFile.read(repo, _1) }
      raise Runs::Failure.new("refused", "main has #{main ? 'another' : 'no'} deploy key for #{instance.name}") unless main == key["public_key"]

      key
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", e.message)
    end

    # As a new instance's first boot has them: what main lists, then the console's own and the instance's, if it waits for that.
    def wanted_keys(instance, key)
      console = console_public_key
      @console_fingerprint = Integrations::InstanceAccess.fingerprint(console)
      [ *@main, console_line(console), *("#{key['public_key']} #{instance.name}-deploy-key" if key) ].uniq { _1.split(" ").first(2) }
    end

    # Whether the instance has them now.
    def put(instance, log, workspace)
      name = instance.name
      key = approved_key!(instance, workspace) if instance.deploy_key_owed?
      wanted = wanted_keys(instance, key)
      host = ansible_host(log, workspace, instance.tenant, name)
      found = play!(name, host, log, workspace, failed: "The keys weren't added to #{name}: read the log", "ssh_keys_user" => @ssh_user, "ssh_keys_wanted" => wanted)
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
      play!(name, host, log, workspace, failed: nil, "ssh_keys_keep" => token)
    rescue Runs::Failure
      raise Runs::Failure.new("check_failed", format(UNDONE, name))
    ensure
      @fresh_connection = false
    end

    # Every key that opens the instance, as it was read there.
    def record!(instance, found, key)
      keys = named(found, console: @console_fingerprint, deploy: instance.deploy_key)
      there = keys.map { _1["fingerprint"] }
      left = [ *@everywhere.reject { there.include?(_1.fingerprint) }.map(&:name), *(DEPLOY if key && there.exclude?(key["fingerprint"])) ]
      raise Runs::Failure.new("error", "#{instance.name} doesn't report #{left.to_sentence} it was given") if left.any?

      instance.update_columns(ssh_keys: keys, ssh_keys_note: nil, ssh_keys_read_at: Time.current, ssh_keys_unread: nil)
    end

    # What went on where, and what waits: those that waited for the same keys together.
    def summary(tenant, owed, done, off, failed)
      had = [ *@everywhere.map(&:name), *(DEPLOY if Instance.current.where(tenant:).where.not(deploy_key: nil).exists?) ].to_sentence.presence || "its keys"
      owed.group_by(&:last).flat_map { |keys, given| told(keys, given.map(&:first), done, off, failed) }.join(" ").presence || "Every instance had #{had} already."
    end

    def told(keys, given, done, off, failed)
      names = ->(list) { list.map(&:name).to_sentence }
      done, off, failed = [ done, off, failed ].map { _1 & given }
      many = keys.many?
      parts = []
      parts << "#{keys.to_sentence.sub(/\Athe /, 'The ')} #{many ? 'are' : 'is'} on #{names.(done)} now." if done.any? # a key's own name stays as it was given
      parts << "#{names.(off)} #{off.one? ? 'is' : 'are'} off: #{many ? 'they go' : 'it goes'} on once #{off.one? ? "it's" : "they're"} back." if off.any?
      parts << "#{many ? "They aren't" : "It isn't"} on #{names.(failed)}: #{failed.map(&:ssh_keys_note).uniq.join('; ')}." if failed.any?
      parts
    end
  end
end
