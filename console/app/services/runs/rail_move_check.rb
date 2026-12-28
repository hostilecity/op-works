module Runs
  # What the plans of an instance's move between rails may do (RAILS-MOVE, ADR 0026 section 9), when it is proposed, at the apply and
  # at each of its steps: in the network project, the rules that the approval lists and nothing else; in the tenant's root, the
  # instance's network card in place, and its record's address.
  class RailMoveCheck < MoveCheck
    # step: nil for the plans that are approved, else the one that is about to be applied: close, card or open.
    def initialize(change, step: nil)
      super(change, first: step.nil?)
      @step = step
    end

    def refusals(key, plan)
      key == Tenants::Roots::NETWORK ? network(plan) : instance(plan)
    end

    private

    # The step's plan has something that isn't the move's: it was changed by hand, or left by another change.
    def way_on(key) = (". Put the network rules back as main has them (tf-config/bin/tf network), then Resume" if @step && key == Tenants::Roots::NETWORK)

    def network(plan)
      closing = @step == :open ? [] : rules(@change.closing_rules, before: true)
      opening = @step == :close ? [] : rules(@change.opening_rules)
      wrong = plan.managed_changes.reject { |planned| closing.any? { _1.ends?(planned) } || opening.any? { _1.makes?(planned) } }.map { words(_1) } + unsaid(plan)
      there = plan.resource_actions.keys + plan.state_resources
      wrong + (@step == :close ? [] : opening.reject { there.include?(_1.address) }.map { "leave #{_1.address} out" })
    end

    # Each with the state of the file it is in once this is done, which has its instance's name and port.
    def rules(list, before: false)
      list.map { |rule| ReachWork::ReachRule.new(rule, before ? {} : @change.tenant_access_for(rule["tenant"])) }
    end

    def instance(plan)
      vm, record = "module.#{@name}.vsphere_virtual_machine.this", "module.#{@name}.cloudflare_record.this[0]"
      changes = plan.managed_changes
      wrong = changes.filter_map do |change|
        next words(change) unless [ vm, record ].include?(change["address"]) && change.dig("change", "actions") == %w[update]

        changed = change["address"] == vm ? beyond_network(change) : self.class.record_beyond(change, %w[content])
        "change #{change['address']}'s #{changed.first(3).to_sentence}" if changed.any?
      end + unsaid(plan)
      wrong << "leave its network card as it is" if @first && changes.none? { _1["address"] == vm }
      wrong + long_lived(plan, record)
    end

    # An output that isn't its address, or anything the plan says that nothing here reads.
    def unsaid(plan)
      plan.output_changes.keys.reject { _1 == "#{@name}-ipv4" }.map { "change the output #{_1}" } + plan.unread_changes.map { |section, address| "do more than it says (#{section.humanize(capitalize: false)}: #{address})" }
    end

    # OPNsense forgets the old address within RailMoveRequest::SETTLES only when the record doesn't live longer.
    def long_lived(plan, record)
      life = plan.resources_of("cloudflare_record", side: "before")[record].to_h["ttl"].to_i
      @first && life > RailMoveRequest::RECORD_LIFE.to_i ? [ "move an instance whose DNS record still lives #{life / 60} minutes (apply main first)" ] : []
    end
  end
end
