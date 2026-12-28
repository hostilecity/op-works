module Runs
  # What ssh_keys.yml says of an instance (SSH-KEYS): every key its admin user can be signed in to with, as it was read there. For
  # the run that adds keys (Runs::SshKeysJob) and the one that only reads them (Runs::SshKeysReadJob).
  module SshKeysReport
    extend ActiveSupport::Concern
    include AnsibleWork

    MARKER = "OP_WORKS_SSH_KEYS ".freeze

    private

    # One play on the instance, and its report. failed: what to say when it didn't finish.
    def play!(name, host, log, workspace, failed:, **vars)
      after = @run.log_lines.maximum(:position) || 0
      recap = playbook(log, workspace, host, {}, check: false, file: "ssh_keys.yml", extra_vars: vars)
      refuse_unreached!(name)
      raise Runs::Failure.new("check_failed", failed) unless recap&.finished?

      report(after) or raise Runs::Failure.new("error", "The play's report isn't the shape ssh_keys.yml prints")
    end

    # This play's own report, never an earlier one's.
    def report(after)
      said = play_messages(@run, MARKER, after:).last or return
      found = JSON.parse(said.delete_prefix(MARKER))
      found if found.is_a?(Hash) && found["keys"].is_a?(Array) && found["keys"].all? { _1.is_a?(Hash) && _1["fingerprint"].is_a?(String) }
    rescue JSON::ParserError
      nil
    end

    # As Instance#ssh_keys keeps them. console: the console's own key's fingerprint; deploy: the tenant's deploy key, or nil.
    def named(found, console:, deploy:)
      found.map do |one|
        kind = { console => "console", deploy&.fingerprint => "deploy" }.fetch(one["fingerprint"], "personal")
        { "name" => { "console" => "Console", "deploy" => deploy&.name }.fetch(kind) { one["comment"].to_s.first(255).presence || "Unnamed" }, "fingerprint" => one["fingerprint"].first(64), "kind" => kind }
      end
    end
  end
end
