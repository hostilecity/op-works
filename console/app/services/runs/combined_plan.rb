module Runs
  # The plans of a change that spans more than one Terraform root (a tenant's first change: the host root's port group,
  # then the network project's VLAN device, ADR 0021 section 5), as one: one summary, and one fingerprint over every
  # root's, so one approval binds them all and the apply applies none unless each merged plan is the approved one.
  class CombinedPlan
    # plans: { root key => TerraformPlan }, in the order they apply.
    def initialize(plans) = @plans = plans

    attr_reader :plans

    # Each root's summary, named: "host: 1 to add, 0 to change, 0 to destroy. network: No changes."
    def summary = plans.map { |key, plan| "#{key}: #{plan.summary}" }.join(" ")

    # Keyed like each root's, over the roots in order and their own fingerprints: a change to any root, or to the order,
    # is another fingerprint.
    def fingerprint(whole: false) = OpenSSL::HMAC.hexdigest("SHA256", TerraformPlan.fingerprint_key, plans.map { |key, plan| [ key, plan.fingerprint(whole:) ] }.to_json)

    # nil as soon as one root's is.
    def exact_fingerprint
      each = plans.map { |key, plan| [ key, plan.exact_fingerprint ] }
      OpenSSL::HMAC.hexdigest("SHA256", TerraformPlan.fingerprint_key, each.to_json) if each.all?(&:last)
    end

    def approved_as?(hash) = [ fingerprint, fingerprint(whole: true) ].include?(hash) # as TerraformPlan's

    # Whether an apply would do nothing in any of them.
    def no_changes? = plans.values.all?(&:no_changes?)

    def power_off? = plans.values.any?(&:power_off?)

    def powering_off = plans.values.flat_map(&:powering_off).uniq

    def off_already = plans.values.flat_map(&:off_already).uniq

    def found_off = plans.values.flat_map(&:found_off).uniq

    def instances = plans.values.flat_map(&:instances)

    def destroying = plans.values.flat_map(&:destroying)

    # Every root's managed resource changes (Cloudflare Access's plan guard).
    def managed_changes = plans.values.flat_map(&:managed_changes)

    # Every root's VMs (VM-ONE-SHAPE's disk check).
    def disk_refusals(deleting: [], growing: [], rebuilding: nil, rebuilt_from: nil, rebuild_mac: nil)
      plans.values.flat_map { _1.disk_refusals(deleting:, growing:, rebuilding:, rebuilt_from:, rebuild_mac:) }
    end

    # Whether every root's does nothing.
    def does_nothing? = plans.values.all?(&:does_nothing?)

    def new_volume_files = plans.values.map(&:new_volume_files).reduce({}, :merge)

    # Named by root, since two roots may hold one address.
    def removing(pattern) = plans.flat_map { |key, plan| plan.removing(pattern).map { "#{_1} (#{key})" } }
  end
end
