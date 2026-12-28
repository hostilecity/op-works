module Runs
  # What ssh_keys.yml says of an instance (SSH-KEYS): every key its admin user can be signed in to with, as it was read there. For
  # the run that adds keys (Runs::SshKeysJob) and the one that only reads them (Runs::SshKeysReadJob).
  module SshKeysReport
    extend ActiveSupport::Concern
    include AnsibleWork

    MARKER = "OP_WORKS_SSH_KEYS ".freeze
    TOKEN = /\A\h{32}\z/
    UNDONE = "The console couldn't sign in to %s again, so it puts its old keys back by itself within 2 minutes".freeze
    OFF = "It's off".freeze

    private

    # One play on the instance, and its report. failed: what to say when it didn't finish.
    def play!(name, host, log, workspace, failed:, **vars)
      after = @run.log_lines.maximum(:position) || 0
      recap = playbook(log, workspace, host, {}, check: false, file: "ssh_keys.yml", extra_vars: vars)
      refuse_unreached!(name)
      raise Runs::Failure.new("check_failed", failed) unless recap&.finished?

      report(after) or raise Runs::Failure.new("error", "The play's report isn't the shape ssh_keys.yml prints")
    end

    # The second play of a change: by a connection of its own, it calls the instance's undo off.
    def keep!(name, host, log, workspace, token)
      raise Runs::Failure.new("error", "The play's report isn't the shape ssh_keys.yml prints") unless TOKEN.match?(token)

      @fresh_connection = true
      play!(name, host, log, workspace, failed: nil, "ssh_keys_keep" => token)
    rescue Runs::Failure
      raise Runs::Failure.new("check_failed", format(UNDONE, name))
    ensure
      @fresh_connection = false
    end

    # This play's own report, never an earlier one's: every part of it, or nil. The log cuts a long line, so many keys come in several.
    def report(after)
      parts = play_messages(@run, MARKER, after:).map { JSON.parse(_1.delete_prefix(MARKER)) }
      return unless parts.any? && parts.all? { |part| part.is_a?(Hash) && part["keys"].is_a?(Array) && part["keys"].all? { _1.is_a?(Hash) && _1["fingerprint"].is_a?(String) } }

      parts.first.merge("keys" => parts.flat_map { _1["keys"] }) if parts.map { _1["part"] } == [ *1..parts.first["parts"].to_i ]
    rescue JSON::ParserError
      nil
    end

    # The console's own public key, as the worker derives it from the one it signs in with.
    def console_public_key = Integrations::Checks::VmAccess.public_key(@credentials.fetch("vm_access")) || raise(Runs::Failure.new("refused", "the Instance access key can't be read: test it in Settings, Integrations"))

    # The keys main lists for a tenant's instances.
    def listed_keys(workspace, tenant) = ConsoleKey.listed(var_files(workspace, root_dir(workspace, tenant)).map { _1.delete_prefix("-var-file=") })

    # A line for the console's own key.
    def console_line(key) = "#{key.split(' ').first(2).join(' ')} #{ConsoleKey::COMMENT}"

    # As Instance#ssh_keys keeps them. console: the console's own key's fingerprint; deploy: the tenant's deploy key, or nil.
    def named(found, console:, deploy:)
      found.map do |one|
        kind = { console => "console", deploy&.fingerprint => "deploy" }.fetch(one["fingerprint"], "personal")
        { "name" => { "console" => "Console", "deploy" => deploy&.name }.fetch(kind) { one["comment"].to_s.first(255).presence || "Unnamed" }, "fingerprint" => one["fingerprint"].first(64), "kind" => kind, "limited" => (true if one["limited"] == true) }.compact
      end
    end
  end
end
