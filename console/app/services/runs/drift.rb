module Runs
  # What differs for one instance (P1-DRIFT, FR-1.2, AC-1.2), from a plan's JSON:
  # - outside: resource_drift, what changed in vSphere or Cloudflare outside Terraform (before: state, after: refreshed).
  # - unapplied: resource_changes updates, what git declares that isn't applied yet (before: refreshed, after: config).
  #
  # Values are kept only for the settings named here, shown as people read them. Any other attribute that differs is
  # listed by name alone: some hold tokens (a VM's extra_config carries its agent's enrollment token), and the plan's
  # JSON marks only some values sensitive.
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

    def initialize(plan) = @plan = plan

    # [{ "kind", "resource", "setting", "from", "to" }] for the module instance at this address.
    def for(address)
      entries(@plan["resource_drift"], address, "outside") + entries(updates, address, "unapplied")
    end

    private

    def updates = Array(@plan["resource_changes"]).select { _1.dig("change", "actions") == [ "update" ] }

    def entries(changes, address, kind)
      Array(changes).select { _1["module_address"] == address && _1["mode"] != "data" }.flat_map do |change|
        before = change.dig("change", "before") || {}
        after = change.dig("change", "after") || {}
        unknown = change.dig("change", "after_unknown") || {}
        named = SETTINGS.fetch(change["type"], {})
        differing = (before.keys | after.keys).reject { IGNORED.include?(_1) || before[_1] == after[_1] }
        settings = differing.select { named.key?(_1) }.map do |key|
          read = named[key].read
          { "kind" => kind, "resource" => change["type"], "setting" => named[key].label,
            "from" => read.(before[key]), "to" => unknown[key] == true ? "known after apply" : read.(after[key]) }
        end
        others = differing.reject { named.key?(_1) }.sort
        others.any? ? settings << { "kind" => kind, "resource" => change["type"], "setting" => "Other settings", "names" => others } : settings
      end
    end
  end
end
