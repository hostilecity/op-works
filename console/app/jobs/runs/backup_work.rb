module Runs
  # What the backup jobs share (P5-RUNS, ADR 0018): the host's backup_agent inputs from the inventory, the Backup
  # bucket's reader, masked in the log before it is used, and the latest pg_dump object per database.
  module BackupWork
    extend ActiveSupport::Concern
    include AnsibleWork

    PERIODS = %w[daily weekly monthly].freeze

    private

    # The backup_agent inputs the inventory gave the host, or Runs::Failure when it has none.
    def backup_inputs!
      method = @hostvars["backup_agent_method"]
      raise Runs::Failure.new("refused", "#{@hostvars['instance_name']} has no backup policy on main") unless method

      { "method" => method, "databases" => Array(@hostvars["backup_agent_databases"]), "interval" => @hostvars["backup_agent_interval"] }
    end

    def bucket_reader(log)
      integration = Integration.for("backup_bucket")
      raise Runs::Failure.new("error", "the Backup bucket isn't set up in Settings, Integrations") unless integration.set_up?

      credential = integration.credential
      Integrations::BackupBucket.secrets(credential, "backup_bucket").each { |name, value| log.add_secret(name, value) }
      @bundle = Integrations::BackupBucket.parse(credential)
      Integrations::BackupBucket::Reader.new(bucket: integration.settings.fetch("bucket"), key: @bundle["reader"], beat: -> { @run.beat! },
                                             on_token: ->(token) { log.add_secret("backup_bucket_token", token) })
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "the Backup bucket's keys can't be opened by this worker: save them again in Settings, Integrations")
    rescue Integrations::BackupBucket::Unreadable => e
      raise Runs::Failure.new("error", "the Backup bucket can't be used: #{e.message}")
    end

    # The newest pg_dump object of each database, from any period's folder: { database => Entry or nil }. Names carry
    # the time, so the greatest name is the newest.
    def latest_dumps(reader, instance, databases)
      databases.index_with do |db|
        PERIODS.flat_map { reader.list("pgdump/#{_1}/#{instance}/#{db}/") }.max_by { _1.name.split("/").last }
      end
    rescue Integrations::BackupBucket::Reader::Refused, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the Backup bucket couldn't be read: #{e.message}")
    end
  end
end
