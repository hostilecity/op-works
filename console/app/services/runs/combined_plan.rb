module Runs
  # The plans of a change that spans more than one Terraform root (a tenant's first change: the host root's port group,
  # then the network project's VLAN device, ADR 0021 section 5), as one: one summary, and one fingerprint over every
  # root's, so one approval binds them all and the apply applies none unless each merged plan is the approved one.
  class CombinedPlan
    # plans: { project => TerraformPlan }, in the order they apply.
    def initialize(plans) = @plans = plans

    attr_reader :plans

    # Each root's summary, named: "host: 1 to add, 0 to change, 0 to destroy. network: No changes."
    def summary = plans.map { |project, plan| "#{project}: #{plan.summary}" }.join(" ")

    # Keyed like each root's, over the roots in order and their own fingerprints: a change to any root, or to the order,
    # is another fingerprint.
    def fingerprint = OpenSSL::HMAC.hexdigest("SHA256", TerraformPlan.fingerprint_key, plans.map { |project, plan| [ project, plan.fingerprint ] }.to_json)

    def power_off? = plans.values.any?(&:power_off?)

    def instances = plans.values.flat_map(&:instances)

    def destroying = plans.values.flat_map(&:destroying)

    # Named by root, since two roots may hold one address.
    def removing(pattern) = plans.flat_map { |project, plan| plan.removing(pattern).map { "#{_1} (#{project})" } }
  end
end
