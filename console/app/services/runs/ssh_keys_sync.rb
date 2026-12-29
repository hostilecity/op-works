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
      files = [ "tf-config/shared.tfvars", Generated::PersonalKeysFile::PATH ].map { @repo.join(_1) }.select(&:file?)
      own = Integrations::InstanceAccess.current
      found = ConsoleKey.listed(files).to_h do |line|
        key, comment = SshKey.read(line), line.split(" ", 3)[2]
        [ Integrations::InstanceAccess.fingerprint(key), { name: (comment.presence || "Unnamed").first(255), public_key: key } ]
      end.except(own)
      SshKey.transaction do
        RequestLock.take
        SshKey.personal.where.not(fingerprint: found.keys).delete_all
        first = SshKey.personal.none? # a new console takes main's list as it is
        found.each do |fingerprint, values|
          row = SshKey.personal.find_or_initialize_by(fingerprint:)
          row.stranger = !first if row.new_record?
          row.update!(kind: "personal", main_at: @now, **values)
        end
      end
    end

    # main has no deploy key: one made here waits for the next instance's change; one that is being removed, or that only main had, goes.
    def gone(row)
      return unless row

      return row.gone! if row.removing_at

      row.made_at ? row.update!(main_at: nil) : row.destroy!
    end

    def deploy
      key = Generated::DeployKeyFile.read(@repo, @tenant)
      SshKey.transaction do
        RequestLock.take
        row = SshKey.deploy_of(@tenant)
        next gone(row) unless key

        found = Integrations::InstanceAccess.fingerprint(key)
        next row.update!(main_at: @now) if row&.fingerprint == found
        next if row && row.main_at.nil? # made here since, and not on main yet: the next instance's change writes it

        (row || SshKey.new(kind: "deploy", tenant: @tenant)).update!(name: @tenant, public_key: key, fingerprint: found, made_by_label: nil, made_at: nil, main_at: @now, used_at: nil, everywhere_at: nil)
      end
    end
  end
end
