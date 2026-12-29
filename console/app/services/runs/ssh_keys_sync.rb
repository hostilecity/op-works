module Runs
  # Records which keys main lists (SSH-KEYS), from a plan of main, for the web app, which has no checkout: the personal ones in
  # admin_ssh_public_keys, and each of the tenant's instances' own deploy key. Main is the list: a key on it that isn't the one
  # made here takes its place, as one nobody made here.
  class SshKeysSync
    # now: when the plan that read main began. names: the instances it saw.
    def initialize(repo:, tenant:, log:, now: Time.current, names: [])
      @repo = Pathname(repo)
      @tenant = tenant
      @log = log
      @now = now
      @names = names
    end

    def call
      record { personal }
      record { deploy }
    end

    private

    # What is wrong with the one says nothing of the other.
    def record
      yield
    rescue Runs::Failure, Generated::Refused, SshKey::Refused, ActiveRecord::RecordInvalid => e
      @log.console("The SSH keys on main weren't recorded: #{e.message}")
    end

    def personal
      Generated::PersonalKeysFile.check!(@repo)
      files = [ Generated::PersonalKeysFile::SHARED, Generated::PersonalKeysFile::PATH ].map { @repo.join(_1) }.select(&:file?)
      removed = Generated::RemovedKeysFile.read(@repo)
      own = Integrations::InstanceAccess.current
      found = ConsoleKey.listed(files).to_h do |line|
        key, comment = SshKey.read(line), line.split(" ", 3)[2]
        [ Integrations::InstanceAccess.fingerprint(key), { name: (comment.presence || "Unnamed").first(255), public_key: key } ]
      end
      SshKey.transaction do
        RequestLock.take
        SshKey.addable! unless Generated::PersonalKeysFile.shared_lines(@repo)
        SshKey.console_seen!(own) if found.key?(own)
        taken = SshKey.taken?
        first = !taken && SshKey.personal.none? # a new console takes main's list as it is, once: asked before any goes
        SshKey.taken!(found.reject { |_, values| values[:name] == ConsoleKey::COMMENT }.keys) unless taken
        found = found.except(own, *ConsoleKeyRotation.fingerprints)
        # While its own isn't known, as after a test that failed, that one is neither a person's nor an earlier one.
        found = found.reject { |fingerprint, _| SshKey.earlier_console?(fingerprint, own: nil) } unless own
        # A plan that read main before a key was taken off it still finds it there.
        found = found.except(*RemovedSshKey.where(created_at: @now..).pluck(:fingerprint))
        RemovedSshKey.take!(removed.reject { found.key?(_1["fingerprint"]) }, now: @now)
        SshKey.personal.where.not(fingerprint: found.keys).delete_all
        found.each do |fingerprint, values|
          row = SshKey.personal.find_or_initialize_by(fingerprint:)
          approved = SshKey.merged_with(values[:public_key]) if row.new_record? || row.stranger
          row.stranger = !first if row.new_record?
          row.assign_attributes(stranger: false, everywhere_at: nil) if row.earlier_console?
          row.assign_attributes(stranger: false, made_by_label: approved.requested_by_label, made_at: approved.created_at, replaces: approved.rotates_key) if approved
          row.everywhere_at ||= @now if approved&.state == "applied"
          row.update!(kind: "personal", main_at: @now, **values)
        end
      end
    end

    # Each instance's own (InstanceKey). A plan that read main before a change put a key there says nothing of it, and none says anything of
    # an instance that is being moved or renamed, whose file has the other name or tenant already (as Runs::InstanceSync).
    def deploy
      InstanceKey.carry_over!(@tenant)
      moving = ChangeRequest.moving_names(@tenant) | ChangeRequest.moved_since(@tenant, @now) | ChangeRequest.renames_unsettled(@tenant, seen: @names, since: @now)
      Instance.current.where(tenant: @tenant, in_git: true).where.not(name: moving).order(:name).each do |instance|
        next if (since = instance.deploy_key&.fetch("main_at", nil)) && Time.zone.parse(since) >= @now

        found = Generated::InstanceKeyFile.read(@repo, @tenant, instance.name)
        kept = instance.deploy_key
        instance.update!(old_deploy_keys: Generated::OldKeysFile.read(@repo, @tenant, instance.name).pluck("fingerprint"))
        next (instance.update!(deploy_key: nil) if kept&.fetch("main_at", nil)) unless found

        fingerprint = Integrations::InstanceAccess.fingerprint(found)
        next (instance.update!(deploy_key: kept.merge("main_at" => @now.utc.iso8601(6))) if kept["main_at"].nil?) if kept&.fetch("fingerprint") == fingerprint

        merged = InstanceKey.merged(@tenant, instance.name)
        next instance.update!(deploy_key: InstanceKey.record(merged)) if merged&.fetch("public_key") == found

        had = kept ? [ *kept["instead_of"], (kept["fingerprint"] unless kept["stranger"]) ].compact - [ fingerprint ] : []
        instance.update!(deploy_key: { "public_key" => found, "fingerprint" => fingerprint, "main_at" => @now.utc.iso8601(6), "stranger" => true, "instead_of" => had.presence }.compact)
      end
    end
  end
end
