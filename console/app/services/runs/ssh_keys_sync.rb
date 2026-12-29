module Runs
  # Records which keys main lists (SSH-KEYS), from a plan of main, for the web app, which has no checkout: the personal ones in
  # admin_ssh_public_keys, and the tenant's deploy key. Main is the list: a deploy key on it that isn't the one made here
  # takes its place, as one nobody made here.
  class SshKeysSync
    def initialize(repo:, tenant:, log:, now: Time.current)
      @repo = Pathname(repo)
      @tenant = tenant
      @log = log
      @now = now
    end

    def call
      personal
      deploy if Tenants::Roots::NAME.match?(@tenant)
    rescue Runs::Failure, Generated::Refused, SshKey::Refused, ActiveRecord::RecordInvalid => e
      @log.console("The SSH keys on main weren't recorded: #{e.message}")
    end

    private

    def personal
      Generated::PersonalKeysFile.check!(@repo)
      files = [ Generated::PersonalKeysFile::SHARED, Generated::PersonalKeysFile::PATH ].map { @repo.join(_1) }.select(&:file?)
      own = Integrations::InstanceAccess.current
      found = ConsoleKey.listed(files).to_h do |line|
        key, comment = SshKey.read(line), line.split(" ", 3)[2]
        [ Integrations::InstanceAccess.fingerprint(key), { name: (comment.presence || "Unnamed").first(255), public_key: key } ]
      end
      listed = found.key?(own)
      found = found.except(own)
      # While its own isn't known, as after a test that failed, that one is neither a person's nor an earlier one.
      found = found.reject { |fingerprint, _| SshKey.console_was?(fingerprint) } unless own
      SshKey.transaction do
        RequestLock.take
        SshKey.addable! unless Generated::PersonalKeysFile.shared_lines(@repo)
        SshKey.console_seen!(own) if listed
        taken = SshKey.taken?
        first = !taken && SshKey.personal.none? # a new console takes main's list as it is, once: asked before any goes
        SshKey.taken!(found.keys) unless taken
        SshKey.personal.where.not(fingerprint: found.keys).delete_all
        found.each do |fingerprint, values|
          row = SshKey.personal.find_or_initialize_by(fingerprint:)
          approved = SshKey.merged_with(values[:public_key]) if row.new_record? || row.stranger
          row.stranger = !first if row.new_record?
          row.assign_attributes(stranger: false, everywhere_at: nil) if row.earlier_console?
          row.assign_attributes(stranger: false, made_by_label: approved.requested_by_label, made_at: approved.created_at) if approved
          row.everywhere_at ||= @now if approved&.state == "applied"
          row.update!(kind: "personal", main_at: @now, **values)
        end
      end
    end

    def deploy
      key = Generated::DeployKeyFile.read(@repo, @tenant)
      SshKey.transaction do
        RequestLock.take
        row = SshKey.deploy_of(@tenant)
        next row&.update!(main_at: nil) unless key

        found = Integrations::InstanceAccess.fingerprint(key)
        next row.update!(main_at: @now) if row&.fingerprint == found
        next if row && row.main_at.nil? # made here since, and not on main yet: the next instance's change writes it

        (row || SshKey.new(kind: "deploy", tenant: @tenant)).update!(name: @tenant, public_key: key, fingerprint: found, made_by_label: nil, made_at: nil, main_at: @now, used_at: nil, everywhere_at: nil)
      end
    end
  end
end
