module Runs
  # What differs for one instance (P1-DRIFT, FR-1.2, AC-1.2), from a plan's JSON:
  # - outside: resource_drift, what changed in vSphere or Cloudflare outside Terraform (before: state, after: refreshed).
  # - unapplied: resource_changes, what git declares that isn't applied yet (before: refreshed, after: config). The part
  #   of an update that only puts an outside change back is left out: it is the same difference, already shown.
  #
  # Values are kept only for the settings named here, shown as people read them, and never when the plan marks them
  # sensitive. Any other attribute that differs is listed by name alone: some hold tokens (a VM's extra_config carries
  # its agent's enrollment token), and the plan's JSON marks only some values sensitive.
  #
  # Each entry: { "kind", "resource" (its address), "setting", and "from"/"to", or "names", or "change" }.
  class Drift
    Setting = Data.define(:label, :read)

    GB = ->(mb) { mb && "#{mb % 1024 == 0 ? mb / 1024 : (mb / 1024.0).round(1)} GB" }
    SETTINGS = {
      "vsphere_virtual_machine" => {
        "num_cpus" => Setting.new("CPUs", ->(v) { v&.to_s }),
        "memory" => Setting.new("Memory", GB),
        "disk" => Setting.new("Disk", ->(v) { Array(v).first&.dig("size")&.then { "#{_1} GB" } }),
        "guest_id" => Setting.new("Guest OS ID", ->(v) { v }),
        "name" => Setting.new("Name in vSphere", ->(v) { v })
      },
      "cloudflare_record" => {
        "content" => Setting.new("DNS address", ->(v) { v }),
        "name" => Setting.new("DNS name", ->(v) { v }),
        "proxied" => Setting.new("Proxied by Cloudflare", ->(v) { v.nil? ? nil : (v ? "yes" : "no") })
      }
    }.freeze
    # Attributes the provider fills in or recomputes on every refresh: never drift on their own.
    IGNORED = %w[id moid uuid change_version default_ip_address guest_ip_addresses power_state reboot_required vmx_path
                 imported vapp_transport modified_on created_on hostname metadata ttl].freeze
    # What modules/vm's lifecycle ignore_changes lists, so a change there outside Terraform is expected and never put
    # back: cloud-init clears its userdata after the first boot (extra_config); ovf_deploy and datacenter_id matter only
    # at creation; and the controller counts are as the import recorded them (VM-ONE-SHAPE).
    IGNORED_OUTSIDE = { "vsphere_virtual_machine" => %w[extra_config ovf_deploy datacenter_id scsi_controller_count sata_controller_count
                                                        ide_controller_count nvme_controller_count] }.freeze
    REPLACE = [ %w[delete create], %w[create delete] ].freeze
    WHOLE = { %w[create] => "Would be created", %w[delete] => "Would be deleted" }.freeze
    NOTHING = [ nil, "", [], {} ].freeze
    QUIET = [ %w[no-op], %w[read] ].freeze

    # Whether a setting changed outside Terraform. The apply that makes a thing records what git doesn't set as null, and the
    # next refresh reads the same nothing as an empty list or text (a record's tags, a VM's pci_device_id). A value that
    # was there and is gone, or came from nothing, is a change; so is false or 0.
    def self.same_outside?(before, after) = before == after || [ before, after ].all? { NOTHING.include?(_1) }

    # Whether such an entry of resource_drift says anything but that.
    def self.outside?(change)
      before, after = change["change"].to_h.values_at("before", "after")
      return true unless before.is_a?(Hash) && after.is_a?(Hash) && before != after

      (before.keys | after.keys).any? { !same_outside?(before[_1], after[_1]) }
    end

    def initialize(plan) = @plan = plan

    def for(address)
      outside = changes("resource_drift", address)
      put_back = outside.to_h { [ _1["address"], _1.dig("change", "before") || {} ] }
      outside.flat_map { entries(_1, "outside") } + changes("resource_changes", address).flat_map { entries(_1, "unapplied", put_back) }
    end

    private

    def changes(key, address)
      Array(@plan[key]).select { _1["module_address"] == address && _1["mode"] != "data" && !QUIET.include?(_1.dig("change", "actions")) && !TerraformPlan.marker_create?(_1) }
    end

    def entries(change, kind, put_back = {})
      actions = change.dig("change", "actions")
      row = { "kind" => kind, "resource" => change["address"] }
      return [ row.merge("setting" => "Whole resource", "change" => "Deleted outside Terraform") ] if kind == "outside" && actions == %w[delete]
      return [ whole(row, actions) ] unless actions == %w[update] || REPLACE.include?(actions)

      before, after, unknown = change.fetch("change").values_at("before", "after", "after_unknown").map { _1 || {} }
      sensitive = change.fetch("change").values_at("before_sensitive", "after_sensitive")
      restored = put_back.fetch(change["address"], {})
      ignored = IGNORED + (kind == "outside" ? IGNORED_OUTSIDE.fetch(change["type"], []) : [])
      differing = (before.keys | after.keys).reject do |key|
        same = kind == "outside" ? self.class.same_outside?(before[key], after[key]) : before[key] == after[key]
        ignored.include?(key) || (same && !marked?(unknown[key])) || (restored.key?(key) && restored[key] == after[key])
      end
      named = SETTINGS.fetch(change["type"], {})
      settings = differing.filter_map { |key| named[key] && setting(row, named[key], key, before, after, unknown, sensitive) }
      shown = settings.map { _1.delete(:key) }
      others = (differing - shown).sort
      (REPLACE.include?(actions) ? [ whole(row, actions) ] : []) + settings + (others.any? ? [ row.merge("setting" => "Other settings", "names" => others) ] : [])
    end

    def whole(row, actions)
      text = REPLACE.include?(actions) ? "Would be replaced" : WHOLE.fetch(actions, "Would change")
      row.merge("setting" => "Whole resource", "change" => text)
    end

    # A named setting's row, or nil when it reads the same both ways (another part of it changed: listed by name).
    def setting(row, named, key, before, after, unknown, sensitive)
      if sensitive.any? { marked?(_1.is_a?(Hash) ? _1[key] : _1) }
        return row.merge(key:, "setting" => named.label, "from" => "(sensitive)", "to" => "(sensitive)")
      end

      from = named.read.(before[key])
      to = marked?(unknown[key]) ? "known after apply" : named.read.(after[key])
      row.merge(key:, "setting" => named.label, "from" => from, "to" => to) unless from == to
    end

    # true, or a structure holding true anywhere: how the plan marks sensitive and unknown values.
    def marked?(value)
      case value
      when true then true
      when Hash then value.values.any? { marked?(_1) }
      when Array then value.any? { marked?(_1) }
      else false
      end
    end
  end
end
