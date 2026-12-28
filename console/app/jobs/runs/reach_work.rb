module Runs
  # The rules a change adds beside a service or an instance (SERVICE-REACH, ChangeReach), in its propose and apply runs: one approval
  # binds the network project's plan and the change's own, and the rules are applied first, under the network project's lock, held only
  # for that. Once they are, they stay, and the change goes on without them (ChangeReach#opens_reach?), tried again too.
  #
  # The network plan may do nothing but make the very rules that the approval lists, each as it says: the filter of an outbound rule,
  # or for a rule in another tenant its filter with the aliases of the instance and the port. Anything else in it, from this change or
  # left on main by another, refuses the change.
  module ReachWork
    # What such an approval binds to, for a services change: the network plan, and its own (ServicesPlan or TunnelPlan).
    BoundPlan = Data.define(:fingerprint, :whole, :summary) do
      def self.for(rules, own)
        fingerprint, whole = [ [ rules.fingerprint, own.fingerprint ], [ rules.fingerprint(whole: true), own.try(:whole) || own.fingerprint ] ]
                               .map { |each| OpenSSL::HMAC.hexdigest("SHA256", Runs::TerraformPlan.fingerprint_key, each.to_json) }
        new(fingerprint:, whole:, summary: "Rules: #{rules.summary} #{own.summary}".strip)
      end

      def approved_as?(hash) = [ fingerprint, whole ].include?(hash) # as Runs::TerraformPlan's

      def power_off? = false
    end

    # A request's: every root's plan as one, and the instance's own for its summary.
    class RequestPlan < Runs::CombinedPlan
      attr_reader :own

      def initialize(rules, own, root:)
        super({ Tenants::Roots::NETWORK => rules, root => own })
        @own = own
      end
    end

    private

    # OPNsense's credential, for a services change whose own run opens no root of the network project.
    def reach_secrets(change, found)
      return found unless change.opens_reach?

      extra = (TerraformWork::NETWORK_NEEDED - @integrations.keys).index_with { Integration.for(_1) }
      missing = extra.values.reject(&:set_up?).map(&:label)
      raise Runs::Failure.new("error", "#{missing.to_sentence} #{missing.one? ? 'is' : 'are'} not set up in Settings, Integrations: this change adds rules") if missing.any?

      @integrations.merge!(extra)
      @credentials.merge!(extra.transform_values(&:credential))
      found.merge(Integrations::Checks::Opnsense.secrets(@credentials["opnsense"], "opnsense_api_key"))
           .merge(Integrations::Checks::StateBucket.secrets(@credentials["state_bucket"], "state_bucket_key"))
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    # The network project's plan for the change's rules, checked, in a workspace of its own; nil when it has none left to apply.
    def reach_plan(change, log, workspace, lock: false)
      return unless change.opens_reach?

      refuse_lost_aliases!(change, log)
      @reach_workspace = root_workspace(workspace, Tenants::Roots::NETWORK)
      root = root_dir(@reach_workspace, Tenants::Roots::NETWORK)
      refuse_bound_values!(@reach_workspace, root)
      terraform_plan(log, @reach_workspace, root, lock:).tap { refuse_reach_plan!(_1, change) }
    end

    # Applies it. Recorded at once, so nothing after it can lose that the rules are there.
    def open_reach!(change, log)
      return unless change.opens_reach?

      steps.start(:allow_reach)
      Runs::TerraformLock.hold(Tenants::Roots::NETWORK) { terraform_apply(log, @reach_workspace, root_dir(@reach_workspace, Tenants::Roots::NETWORK)) }
      change.reach_opened!
      log.console("Applied #{Tenants::Roots.path(Tenants::Roots::NETWORK)}: #{change.reach_rules.size} #{'rule'.pluralize(change.reach_rules.size)} added.")
    end

    # OPNsense is asked for its aliases, once a run: a rule to one that isn't there would let nothing through, or fail halfway.
    # nothing: what wasn't done.
    def refuse_lost_aliases!(change, log, nothing: "nothing was changed")
      return if @aliases_found || !change.opens_reach? || change.reach_aliases.empty?

      rows = Integrations::OpnsenseAliases.new(@integrations["opnsense"], @credentials["opnsense"], beat: -> { @run.beat! }).rows
      OpnsenseAlias.record!(rows)
      gone = change.reach_aliases - rows.map { _1["name"] }
      raise Runs::Failure.new("refused", "OPNsense has no #{'alias'.pluralize(gone.size)} #{gone.to_sentence} any more: make #{gone.one? ? 'it' : 'them'} again first; #{nothing}", plan_again: true) if gone.any?

      @aliases_found = true
      log.console("OPNsense has #{change.reach_aliases.to_sentence}.")
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{log.mask(e.message)}; #{nothing}", plan_again: true)
    end

    # Before the merge, as with the change's other last looks: it waits for approval again.
    def recheck_reach!(change, log)
      return if change.merged?

      refuse_lost_aliases!(change, log, nothing: "nothing was merged")
    rescue Runs::Failure => e
      raise if e.reason == "interrupted"

      refuse_unmerged!(change, e.message)
    end

    def refuse_reach_plan!(plan, change)
      allowed = change.reach_rules.map { ReachRule.new(_1) }
      wrong = plan.managed_changes.filter_map { |planned| "#{planned.dig('change', 'actions').join(' and ')} #{planned['address']}" if allowed.none? { _1.makes?(planned) } }
      wrong += plan.output_changes.keys.map { "change the output #{_1}" }
      if wrong.any?
        raise Runs::Failure.new("refused", "the plan would also #{wrong.first(3).to_sentence}, which this change doesn't list: put the network rules back as main has them first " \
                                           "(tf-config/bin/tf network), then try again; nothing was changed", plan_again: true)
      end

      there = plan.resource_actions.keys + plan.state_resources
      lost = allowed.reject { there.include?(_1.address) }
      raise Runs::Failure.new("refused", "the plan doesn't add the rule to #{lost.map(&:to).to_sentence}: nothing was changed", plan_again: true) if lost.any?
    end

    # One of the change's rules, as the network project's plan has it (modules/tenant_access).
    class ReachRule
      def initialize(rule) = @rule = rule

      def to = @rule["to"]

      def address = %(#{own}.opnsense_firewall_filter.#{outbound? ? 'egress' : 'targets'}["#{@rule['id']}"])

      # Whether the planned change is this rule being made, as the approval says it.
      def makes?(planned)
        return false unless planned.dig("change", "actions") == %w[create]

        after = planned.dig("change", "after").to_h
        case planned["address"]
        when address then outbound? ? outbound_as_said?(after["filter"].to_h) : after.dig("filter", "action") == "pass"
        when %(#{own}.opnsense_firewall_alias.hosts["#{@rule['vm']}"]) then !outbound?
        when %(#{own}.opnsense_firewall_alias.ports["#{@rule['vm']}/#{@rule['port']}"]) then !outbound? && Array(after["content"]).map(&:to_s).sort == @rule["ports"].sort
        end
      end

      private

      def outbound? = @rule.key?("alias")

      def own = "module.#{Generated::TenantAccessFile.module_name(@rule['tenant'])}"

      def outbound_as_said?(filter)
        filter.values_at("action", "protocol") == [ "pass", @rule["protocol"] ] && filter["destination"].to_h.values_at("net", "port") == [ @rule["alias"], @rule["ports"].tr(":", "-") ]
      end
    end
  end
end
