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
    # And a sign-in's (Runs::SignInWork), bound the same way.
    BoundPlan = Data.define(:fingerprint, :whole, :summary) do
      def self.for(rules, own, name: "Rules")
        fingerprint, whole = [ [ rules.fingerprint, own.fingerprint ], [ rules.fingerprint(whole: true), own.try(:whole) || own.fingerprint ] ]
                               .map { |each| OpenSSL::HMAC.hexdigest("SHA256", Runs::TerraformPlan.fingerprint_key, each.to_json) }
        new(fingerprint:, whole:, summary: "#{name}: #{rules.summary} #{own.summary}".strip)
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
    # Asked once more who uses PostgreSQL's port, as the merge can be long ago.
    def open_reach!(change, log)
      if (stale = PostgresUse.stale(change))
        left = if stale == PostgresUse::EXPOSED_SINCE then "Stop exposing it on #{change.instance_name}'s Overview, then try again"
        elsif change.use == PostgresUse::OWN then "Remove it there, then try again"
        else "On its PostgreSQL tab, change who uses it to apps on #{change.instance_name}"
        end
        raise Runs::Failure.new("refused", "#{stale}: nothing was changed. #{left}")
      end
      return unless change.opens_reach?

      steps.start(:allow_reach)
      Runs::TerraformLock.hold(Tenants::Roots::NETWORK) { terraform_apply(log, @reach_workspace, root_dir(@reach_workspace, Tenants::Roots::NETWORK)) }
      change.reach_opened!
      log.console("Applied #{Tenants::Roots.path(Tenants::Roots::NETWORK)}: #{change.reach_rules.size} #{'rule'.pluralize(change.reach_rules.size)} #{change.closes_reach? ? 'removed' : 'added'}.")
    end

    # Ends a merged change of who uses PostgreSQL that main says the opposite of. content: main's services file. Its tenant is planned again,
    # for the pages to have main's services as they are.
    def refuse_off_main!(change, workspace, content)
      return if change.use.nil? || !change.merged? || PostgresUse.others?(YAML.safe_load(content) || {}) == (change.use == PostgresUse::OTHERS)

      expose_port!(change, @run_log) if change.reach_opened?
      change.end_off_main!(actor: Audit::SYSTEM, rules_off: rules_off_main?(change, workspace))
      Runs.refresh_plans!(roots: [ change.root ], actor: Audit::SYSTEM)
      raise Runs::Final.new("refused", "main no longer has it: nothing was changed")
    end

    # Whether main's file of its tenant's rules is without what it opens, or still has what it closes.
    def rules_off_main?(change, workspace)
      return false if change.use_openings.empty?

      file = workspace.join("repo", Generated::TenantAccessFile.path_for(change.use_openings.first["tenant"]))
      has = change.use_openings.any? { |rule| file.file? && file.read.include?(%("#{rule['id']}")) }
      change.closes_reach? ? has : !has
    end

    # PostgreSQL's port is exposed, or isn't any more (PostgresUse), as soon as its rules are applied: they may stay without the rest.
    def expose_port!(change, log)
      port = change.reach.to_h["port"] or return

      ExposeRequest.exposure_applied!(change, port)
      log.console("#{port['name']} is #{port['operation'] == 'expose' ? 'exposed' : 'no longer exposed'} on #{port['vm']}.")
    end

    # OPNsense is asked for its aliases, once a run: a rule to one that isn't there would let nothing through, or fail halfway.
    # nothing: what wasn't done.
    def refuse_lost_aliases!(change, log, nothing: "nothing was changed")
      named = change.moves_rail? ? change.opening_rules.filter_map { _1["alias"] }.uniq : (change.opens_reach? ? change.reach_aliases : [])
      return if @aliases_found || named.empty?

      rows = Integrations::OpnsenseAliases.new(@integrations["opnsense"], @credentials["opnsense"], beat: -> { @run.beat! }).rows
      OpnsenseAlias.record!(rows)
      gone = named - rows.map { _1["name"] }
      raise Runs::Failure.new("refused", "OPNsense has no #{'alias'.pluralize(gone.size)} #{gone.to_sentence} any more: make #{gone.one? ? 'it' : 'them'} again first; #{nothing}", plan_again: true) if gone.any?

      @aliases_found = true
      log.console("OPNsense has #{named.to_sentence}.")
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{log.mask(e.message)}; #{nothing}", plan_again: true)
    end

    # Before the merge, as with the change's other last looks: it waits for approval again.
    def recheck_reach!(change, log)
      return if change.merged?

      first = change.rules_first and raise Runs::Failure.new("refused", "#{ChangeReach.rules_first_words(first).downcase_first}; nothing was merged")
      stale = PostgresUse.stale(change) and raise Runs::Failure.new("refused", "#{stale}: nothing was merged. Reject this change, then make it again")
      refuse_lost_aliases!(change, log, nothing: "nothing was merged")
    rescue Runs::Failure => e
      raise if e.reason == "interrupted"

      refuse_unmerged!(change, e.message)
    end

    def refuse_reach_plan!(plan, change)
      allowed = change.reach_rules.map { ReachRule.new(_1, change.tenant_access_for(_1["tenant"])) }
      raise Runs::Failure.new("refused", "#{plan.unfinished}: nothing was changed", plan_again: true) if plan.unfinished

      closes = change.closes_reach?
      refuse_beyond_rules!(plan, change, plan.managed_changes.reject { |planned| allowed.any? { closes ? _1.ends?(planned) : _1.makes?(planned) } })
      return if closes # one that is gone already is as it was decided

      there = plan.resource_actions.keys + plan.state_resources
      lost = allowed.reject { there.include?(_1.address) }
      raise Runs::Failure.new("refused", "the plan doesn't add the rule to #{lost.map(&:to).to_sentence}: nothing was changed", plan_again: true) if lost.any?
    end

    # other: what the plan does that isn't one of the change's rules.
    def refuse_beyond_rules!(plan, change, other)
      wrong = other.map { |planned| "#{planned.dig('change', 'actions').join(' and ')} #{planned['address']}" } + plan.output_changes.keys.map { "change the output #{_1}" } +
              plan.unread_changes.map { |section, address| "do more than it says (#{section.humanize(capitalize: false)}: #{address})" }
      if wrong.any?
        first = whose_rules(other, change) and raise Runs::Failure.new("refused", "#{ChangeReach.rules_first_words(first).downcase_first}, then try again; nothing was changed", plan_again: true)
        raise Runs::Failure.new("refused", "the plan would also #{wrong.first(3).to_sentence}, which this change doesn't list: put the network rules back as main has them first " \
                                           "(tf-config/bin/tf network), then try again; nothing was changed", plan_again: true)
      end
    end

    # The change on main that some of these are the rules of, not applied yet, or nil.
    def whose_rules(planned, change)
      ChangeRequest.open_on([ Tenants::Roots::NETWORK ], except: change.id).where.not(merge_sha: nil).find do |other|
        own = other.tenant_access_entries.keys.map { "module.#{Generated::TenantAccessFile.module_name(_1)}." }
        planned.any? { _1["address"].to_s.start_with?(*own) }
      end
    end

    # One of the change's rules, as the network project's plan has it (modules/tenant_access). state: its file's.
    class ReachRule
      def initialize(rule, state) = (@rule, @state = rule, state.to_h)

      def to = @rule["to"]

      def address = %(#{own}.opnsense_firewall_filter.#{outbound? ? 'egress' : @rule['opening'] ? 'openings' : 'targets'}["#{@rule['id']}"])

      # Whether the planned change is this rule being made, as the approval says it: from whom, on which interface, to what.
      def makes?(planned)
        return false unless planned.dig("change", "actions") == %w[create]

        after = planned.dig("change", "after").to_h
        case planned["address"]
        when address then passes?(after, planned.dig("change", "after_unknown").to_h)
        when %(#{own}.opnsense_firewall_alias.hosts["#{@rule['vm']}"]) then !outbound? && holds?(after, "host", host_alias, [ vm["host"] ])
        when %(#{own}.opnsense_firewall_alias.ports["#{@rule['vm']}/#{@rule['port']}"]) then !outbound? && holds?(after, "port", port_alias, @rule["ports"])
        end
      end

      # Whether the planned change takes it away: the rule, or an alias that only it used.
      def ends?(planned)
        planned.dig("change", "actions") == %w[delete] &&
          [ address, %(#{own}.opnsense_firewall_alias.hosts["#{@rule['vm']}"]), %(#{own}.opnsense_firewall_alias.ports["#{@rule['vm']}/#{@rule['port']}"]) ].include?(planned["address"])
      end

      private

      def outbound? = @rule.key?("alias")

      def own = "module.#{Generated::TenantAccessFile.module_name(@rule['tenant'])}"

      def vm = @state.dig("vms", @rule["vm"]).to_h

      # The names that its file gives them.
      def host_alias = Generated::TenantAccessFile.host_alias(@rule["vm"])

      def port_alias = Generated::TenantAccessFile.port_alias(@rule["vm"], @rule["port"])

      # From the network of the tenant whose instances it lets out, or in to another's: on its interface, from its addresses.
      def from = @from ||= outbound? ? Tenant.by_key(@rule["tenant"])&.rail_for(@rule["rail"]) : TenantRail.by_key(@rule["from"])

      def destination = outbound? ? [ @rule["alias"], @rule["ports"].tr(":", "-") ] : [ host_alias, port_alias ]

      def passes?(after, unknown)
        filter, on = after["filter"].to_h, after["interface"].to_h
        source, to = filter.values_at("source", "destination").map(&:to_h)
        said = [ on["interface"], *filter.values_at("action", "direction", "protocol"), source["net"], *to.values_at("net", "port") ]
        left = [ on["invert"], source["invert"], to["invert"], source["port"].presence ]
        said.all?(&:present?) && said == [ [ from&.interface_identifier ], "pass", "in", @rule["protocol"], from&.alias_name, *destination ] &&
          left.none? && LEFT.none? { unknown.dig(*_1) }
      end

      # What the rule leaves alone, which would turn it round: never something that only the apply will tell.
      LEFT = [ %w[interface invert], %w[filter source invert], %w[filter destination invert], %w[filter source port] ].freeze

      def holds?(after, type, name, content) = after.values_at("type", "name") == [ type, name ] && content.all?(&:present?) && Array(after["content"]).map(&:to_s).sort == content.sort
    end
  end
end
