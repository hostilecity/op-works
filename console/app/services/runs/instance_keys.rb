module Runs
  # Whose keys an instance's first boot is given (SSH-KEYS), read from the plan that makes it: cloud-init's own list in its user
  # data. So the approval says what the instance gets, not what was asked for. Each is { "name", "fingerprint", "kind" },
  # kind one of console, deploy and personal.
  module InstanceKeys
    # What a list of keys calls an instance's own deploy key (InstanceKey).
    OWN = "its deploy key".freeze

    module_function

    # change: the plan's change of the instance. console: the console's own key's fingerprint. deploy: its own deploy key
    # ("type body") or nil; tenant: the tenant whose key that is, for a change from before a key was one instance's. nil when the plan
    # doesn't say.
    def of(change, console:, deploy: nil, tenant: nil)
      data = change.dig("change", "after").to_h["extra_config"].to_h["guestinfo.userdata"] or return nil
      users = YAML.safe_load(data.unpack1("m").force_encoding(Encoding::UTF_8)).then { _1["users"] if _1.is_a?(Hash) }
      lines = Array(users).grep(Hash).flat_map { Array(_1["ssh_authorized_keys"]) }.grep(String)
      return nil if lines.empty? || lines.any? { _1.split.size < 2 }

      deploy &&= Integrations::InstanceAccess.fingerprint(deploy)
      lines.map { |line| named(line, console:, deploy:, tenant:) }.sort_by.with_index { |key, i| [ %w[personal console deploy].index(key["kind"]), i ] }
    rescue Psych::Exception, ArgumentError
      nil
    end

    def named(line, console:, deploy:, tenant:)
      type, body, comment = line.split(" ", 3)
      fingerprint = Integrations::InstanceAccess.fingerprint("#{type} #{body}")
      case fingerprint
      when console then { "name" => "Console", "fingerprint" => fingerprint, "kind" => "console" }
      when deploy then { "name" => tenant || OWN, "fingerprint" => fingerprint, "kind" => "deploy" }
      else { "name" => comment.presence || "Unnamed", "fingerprint" => fingerprint, "kind" => "personal" }
      end
    end
  end
end
