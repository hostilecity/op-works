module Runs
  # The move check (TENANT-MOVE, ADR 0023 point 5, "The plans and the approval"): what each of a move's three plans may
  # do, checked at proposal, at the apply's plan and at each resume's. Anything else is refused, by address, before
  # anything is applied:
  #
  # - target: the import of exactly the two addresses with the IDs in import_<vm>.tf; an in-place update of the VM within
  #   its network card's port group (or none, for a VM already on the target's port group); and an in-place update of
  #   the record within content (any address, or unknown) and allow_overwrite, which the import doesn't read back
  #   (VM-ONE-SHAPE's spike step 7, #239). The first plan must import both; a resume's imports what's left.
  # - source: forget of resources under module.<vm>, and nothing else; the first plan forgets exactly the VM and its record.
  # - network: the VM's own egress rules, by its access file's egress IDs. One the target already holds is deleted;
  #   another moves onto the target's interface (an update, or a create, alone or replacing it). Nothing on interfaces,
  #   aliases, Kea or another file's objects.
  #
  # VM-ONE-SHAPE's disk check runs on every plan as well (ChangeRequestWork#refuse_disk_changes!).
  class MoveCheck
    RECORD_CHANGES = %w[content allow_overwrite].freeze
    MOVES_ONTO_TARGET = [ %w[update], %w[create], %w[delete create], %w[create delete] ].freeze

    # change: the move. first: the plans the approval binds (both imports due), else a resume's re-plan.
    def initialize(change, first:)
      @change = change
      @first = first
      @name = change.instance_name
    end

    # Raises Runs::Failure (refused) when a root's plan does anything else. plans: { root key => TerraformPlan }.
    def check!(plans)
      plans.each do |key, plan|
        wrong = refusals(key, plan)
        next if wrong.empty?

        raise Runs::Failure.new("refused", "#{Tenants::Roots.label(key)}'s plan would #{wrong.first(3).to_sentence}, which a move never does: nothing was applied#{way_on(key)}")
      end
    end

    # What the root's plan would do that the move may not, in words; empty when it may.
    def refusals(key, plan)
      changes = plan.managed_changes
      if key == @change.root then target(changes)
      elsif key == @change.source_root then source(changes)
      else network(changes)
      end
    end

    private

    def way_on(_key) = nil

    def words(change)
      verbs = (change.dig("change", "importing") ? [ "import" ] : []) + (change.dig("change", "actions") - [ "no-op" ])
      "#{verbs.to_sentence} #{change['address']}"
    end

    def target(changes)
      ids = @change.import_ids
      wrong = changes.filter_map do |change|
        address, actions, importing = change["address"], change.dig("change", "actions"), change.dig("change", "importing")
        next words(change) unless ids.key?(address)
        next "import #{address} as #{importing['id'].to_s.first(80)}, not #{ids[address]}" if importing && importing["id"] != ids[address]
        next if actions == %w[no-op]
        next words(change) unless actions == %w[update]

        changed = address.end_with?(".vsphere_virtual_machine.this") ? beyond_network(change) : beyond_record(change)
        "change #{address}'s #{changed.first(3).to_sentence}" if changed.any?
      end
      return wrong unless @first

      imported = changes.select { _1.dig("change", "importing") }.map { _1["address"] }
      wrong + (ids.keys - imported).map { "leave #{_1} unimported" }
    end

    # The first plan must forget exactly the VM and its record: an empty one would leave them in both states.
    def source(changes)
      wrong = changes.reject { _1["address"].start_with?("module.#{@name}.") && _1.dig("change", "actions") == %w[forget] }.map { words(_1) }
      return wrong unless @first

      forgotten = changes.select { _1.dig("change", "actions") == %w[forget] }.map { _1["address"] }
      wrong + (Generated::MoveFiles.addresses(@name) - forgotten).map { "leave #{_1} unforgotten" }
    end

    def network(changes)
      before = egress_ids(@change.move_restore.to_h["access"])
      after = egress_ids(@change.files.find { _1.key?("access") }&.dig("access", "state"))
      rule = /\Amodule\.access_#{Regexp.escape(@name)}\.opnsense_firewall_filter\.egress\["(?<id>[^"]+)"\]\z/
      interface = @change.target_rail&.interface_identifier
      changes.filter_map do |change|
        id = rule.match(change["address"])&.[](:id)
        actions = change.dig("change", "actions")
        if id && (before - after).include?(id)
          words(change) unless actions == %w[delete]
        elsif id && after.include?(id)
          next words(change) unless MOVES_ONTO_TARGET.include?(actions)

          onto_target(change, interface)
        else
          words(change)
        end
      end
    end

    # A rule moved onto the target: on its interface, known in the plan, and otherwise as it was, but for its source (the
    # tenant's alias in place of the VM's host alias).
    def onto_target(change, interface)
      address = change["address"]
      return "move #{address} while tenant #{@change.root}'s interface isn't known" unless interface.is_a?(String) && interface.present?

      on = change.dig("change", "after", "interface", "interface")
      return "put #{address} on an interface the plan doesn't show" unless on.is_a?(Array) && on.all?(String)
      return "put #{address} on #{on.join(', ')}, not tenant #{@change.root}'s #{interface}" unless on == [ interface ]

      changed = beyond_rule(change)
      "change #{address}'s #{changed.first(3).to_sentence}" if changed.any?
    end

    # What a rule's update or replacement changes besides its interface and its filter's source; nothing for a create.
    def beyond_rule(change)
      before, after, unknown = change.fetch("change").values_at("before", "after", "after_unknown")
      return [] unless before.is_a?(Hash)

      after, unknown = after.to_h, unknown.to_h
      filter = ->(rule) { rule.to_h.except("source") }
      ((before.keys | after.keys) - [ "interface" ]).reject { unknown[_1] == true }.select do |key|
        key == "filter" ? filter.(before[key]) != filter.(after[key]) : before[key] != after[key]
      end
    end

    def egress_ids(state) = Array(state.to_h["egress"]).map { _1["id"] }

    # The VM's attributes an update changes besides its network cards' port group. An attribute only known after the
    # apply (computed) is left out: the provider sets it, not the change.
    def beyond_network(change)
      before, after, unknown = change.fetch("change").values_at("before", "after", "after_unknown").map(&:to_h)
      cards = ->(list, unknowns) { Array(list).each_with_index.map { |card, i| card.to_h.except("network_id", *Array(unknowns)[i].to_h.select { _2 == true }.keys) } }
      (before.keys | after.keys).reject { unknown[_1] == true }.select do |key|
        key == "network_interface" ? cards.(before[key], unknown[key]) != cards.(after[key], unknown[key]) : before[key] != after[key]
      end
    end

    # The record's attributes an update changes besides content and allow_overwrite.
    def beyond_record(change) = self.class.record_beyond(change, RECORD_CHANGES)

    # The record's attributes an update changes besides allowed (step 4's plan allows content alone, Runs::MoveWork#dns).
    def self.record_beyond(change, allowed)
      before, after, unknown = change.fetch("change").values_at("before", "after", "after_unknown").map(&:to_h)
      ((before.keys | after.keys) - allowed).reject { unknown[_1] == true }.select { before[_1] != after[_1] }
    end
  end
end
