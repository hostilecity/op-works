module Runs
  # Puts the keys main lists, the console's own and the instance's own deploy key (InstanceKey) on each of the tenant's instances that
  # isn't known to have those approved for it (SSH-KEYS; ansible/ssh_keys.yml), one after another. In the same write the
  # deploy keys that main says were taken off that instance (Generated::OldKeysFile) go, so it is never without both. So do the keys that
  # were taken off every instance (Generated::RemovedKeysFile), and one whose removal is under way. It takes off nothing else.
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
    DEPLOY = "the deploy key".freeze
    CONSOLE = "the console's new key".freeze
    REMOVED = :removed # what one waits for that may still have a key that was taken off every instance

    def execute(run, log)
      tenant = run.parameters.fetch("tenant")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        @everywhere = noted(tenant) { everywhere!(tenant, workspace) }
        @removed = noted(tenant) { removed(workspace) }
        @new_console = ConsoleKeyRotation.current&.then { _1.new_fingerprint if _1.state == "putting" }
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

    # Whichever way it ended, a rotation of the console's key may go on with it.
    def perform(_run_id) = super.tap { ConsoleKeyRotation.go_on_later! }

    private

    # What holds the whole run up is why each instance that waits still does.
    def noted(tenant)
      yield
    rescue Runs::Failure => e
      why = e.message.sub(/\.? Nothing was \w+\.?\z/, "").sub(/\Amain /, "Main ").first(300)
      SshKey.owed(tenant).each { _1.update_columns(ssh_keys_note: why) }
      raise
    end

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
      waits += ConsoleKeyRotation.current&.owed(tenant).to_a.map { [ _1, CONSOLE ] }
      waits += SshKey.losing(tenant).map { [ _1, REMOVED ] }
      waits.group_by(&:first).transform_values { _1.map(&:last) }.except(*ConsoleKeyRotation.left_out).sort_by { |instance, _| [ MoveRequest.console_vm?(instance) ? 1 : 0, instance.name ] }.to_h
    end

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

    # As a new instance's first boot has them: what main lists, then the console's own and the instance's, if it waits for that.
    def wanted_keys(instance, key)
      console = console_public_key
      @console_fingerprint = Integrations::InstanceAccess.fingerprint(console)
      [ *@main, console_line(console), *("#{key['public_key']} #{instance.name}-deploy-key" if key) ].uniq { _1.split(" ").first(2) }
    end

    # The fingerprints of those that go: never one that belongs there.
    def old_keys(instance, workspace, wanted)
      Generated::OldKeysFile.read(workspace.join("repo"), instance.tenant, instance.name).pluck("fingerprint") - wanted.map { Integrations::InstanceAccess.fingerprint(_1) }
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", e.message)
    end

    # The keys that go from every instance: { fingerprint => name }, main's and those whose removal is under way.
    def removed(workspace)
      going = SshKey.leaving.pluck(:fingerprint, :name)
      Generated::RemovedKeysFile.read(workspace.join("repo")).to_h { [ _1["fingerprint"], _1["name"] ] }.merge(going.to_h, ConsoleKeyRotation.going)
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was changed")
    end

    # Whether the instance has them now.
    def put(instance, log, workspace)
      name = instance.name
      deploy = instance.deploy_key_owed?
      key = approved_key!(instance, workspace) if deploy
      wanted = wanted_keys(instance, key)
      old = deploy ? old_keys(instance, workspace, wanted) : []
      old |= @removed.keys - wanted.map { Integrations::InstanceAccess.fingerprint(_1) } - [ Instance.current.find_by(id: instance.id)&.approved_key ]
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
      keys = named(found, console: @console_fingerprint, deploy: instance.deploy_key)
      there = keys.map { _1["fingerprint"] }
      left = [ *@everywhere.reject { there.include?(_1.fingerprint) }.map(&:name), *(DEPLOY if key && there.exclude?(key["fingerprint"])), *(CONSOLE if @new_console && there.exclude?(@new_console)) ]
      raise Runs::Failure.new("error", "#{instance.name} doesn't report #{left.to_sentence} it was given") if left.any?
      raise Runs::Failure.new("error", "#{instance.name} still reports #{keys.filter_map { @removed[_1['fingerprint']] if old.include?(_1['fingerprint']) }.to_sentence.presence || 'the deploy key'} that was taken off") if keys.any? { old.include?(_1["fingerprint"]) }

      instance.update_columns(ssh_keys: keys, ssh_keys_note: nil, ssh_keys_read_at: Time.current, ssh_keys_unread: nil)
    end

    # What went on where and what came off, by what each waited for.
    def summary(tenant, owed, done, off, failed)
      names = ->(list) { list.map(&:name).to_sentence }
      parts = done.group_by { owed[_1] }.flat_map { |waited, given| told(waited, given, names) }
      parts << "#{names.(off)} #{off.one? ? "is off: that's done once it's" : "are off: that's done once they're"} back." if off.any?
      parts << "#{owed.values_at(*failed).flatten.uniq.many? ? "They weren't" : "It wasn't"} changed on #{names.(failed)}: #{failed.map(&:ssh_keys_note).uniq.join('; ')}." if failed.any?
      had = [ *@everywhere.map(&:name), *(DEPLOY if Instance.current.where(tenant:).where.not(deploy_key: nil).exists?) ].to_sentence.presence || "its keys"
      parts.join(" ").presence || "Every instance had #{had} already."
    end

    # One without a deploy key waited for the old one to come off.
    def told(waited, given, names)
      gone = waited.include?(REMOVED) && @removed.any?
      waited -= [ REMOVED ]
      kept, removed = given.partition(&:deploy_key)
      [ [ kept, waited ], [ removed, waited - [ DEPLOY ] ] ].filter_map { |on, keys| "#{upper(keys)} #{keys.many? ? 'are' : 'is'} on #{names.(on)} now." if on.any? && keys.any? } +
        [ ("The deploy key is off #{names.(removed)} now." if removed.any? && waited.include?(DEPLOY)),
          ("What was removed is off #{names.(given)} now." if gone) ].compact
    end

    # A key's own name stays as it was given.
    def upper(keys) = keys.to_sentence.sub(/\Athe /, "The ")
  end
end
