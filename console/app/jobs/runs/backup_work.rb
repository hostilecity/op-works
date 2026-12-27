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

      { "method" => method, "databases" => Array(@hostvars["backup_agent_databases"]), "interval" => @hostvars["backup_agent_interval"],
        "at" => @hostvars["backup_agent_at"], "zone" => @hostvars["backup_agent_zone"] }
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

    # Each database's newest dump, downloaded and decrypted into the workspace, which is removed with the run.
    def fetch_dumps(log, workspace, databases)
      reader = bucket_reader(log)
      dumps = latest_dumps(reader, databases)
      missing = dumps.select { |_, dump| dump.nil? }.keys
      raise Runs::Failure.new("refused", "no dump in the bucket for #{missing.join(', ')}") if missing.any?

      identity = workspace.join("age-identity")
      File.write(identity, "#{@bundle.fetch('age_identity')}\n", perm: 0o600)
      plain = workspace.join("dumps").tap { FileUtils.mkdir_p(_1, mode: 0o700) }
      dumps.each do |db, dump|
        encrypted = workspace.join("#{db}.dump.age")
        log.console("Downloading #{dump.name} (#{dump.bytes} bytes).")
        reader.download(dump.name, to: encrypted)
        command(log, timeout: self.class::ANSIBLE_TIMEOUT).run([ "age", "--decrypt", "--identity", identity.to_s, "--output", plain.join("#{db}.dump").to_s, encrypted.to_s ],
                                                                chdir: workspace.to_s)
        FileUtils.rm_f(encrypted)
      end
      plain
    rescue Integrations::BackupBucket::Reader::Refused, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the Backup bucket couldn't be read: #{e.message}")
    end

    # The newest pg_dump object of each database, from any period's folder: { database => Entry or nil }. Names carry
    # the time, so the greatest name is the newest.
    def latest_dumps(reader, databases)
      databases.index_with do |db|
        PERIODS.flat_map { reader.list("pgdump/#{_1}/#{backup_folder}/#{db}/") }.max_by { _1.name.split("/").last }
      end
    rescue Integrations::BackupBucket::Reader::Refused, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the Backup bucket couldn't be read: #{e.message}")
    end
  end
end
