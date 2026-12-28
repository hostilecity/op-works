# What differs in a tenant from what main says, as its last plan found it (APPLY-MAIN): its instances' drift, and the rest of
# its root's (tenants.drift). Only what applying main puts right, which is what Put it back is offered for.
class TenantDifferences
  # Rows that no plan of Put it back may do: it only changes what is there.
  NEVER = [ "Would be replaced", "Would be deleted" ].freeze

  def initialize(tenant) = @tenant = tenant

  # { instance => its rows }, by name, for those that have any.
  def instances = (@instances ||= Instance.current.where(tenant: @tenant.key).order(:name).index_with { self.class.of(_1) }.select { |_, rows| rows.any? })

  # The rows of nothing that is an instance's.
  def others = @tenant.drift

  def any? = instances.any? || others.any? || waiting.any?

  # Whether putting the tenant back would put this hostname's tunnel record right: main sets it again, and nothing in the
  # root would be replaced or deleted, which its plan is refused for.
  def restores_record?(hostname)
    others.any? { Runs::TerraformPlan.record_hostname(_1["resource"]) == hostname } &&
      (others + Instance.current.where(tenant: @tenant.key).flat_map(&:drift)).none? { NEVER.include?(_1["change"]) }
  end

  # How many differences there are to see.
  def size = instances.values.sum(&:size) + others.size

  # The changes that can be tried again once this is put back, whatever the plans since have found.
  def waiting = (@waiting ||= ChangeRequest.where(state: "failed", put_back_root: @tenant.key).order(:id).select { _1.replan? && !PutBackFirst.done?(_1) })

  # The names of the instances that are suspended, and whose VM would be changed, which wakes it. One that is off is turned on
  # for it and stopped again (INSTANCE-POWER).
  def asleep = instances.select { |instance, rows| instance.power_state == "suspended" && rows.any? { _1["resource"].to_s.include?(".vsphere_virtual_machine.") } }.keys.map(&:name)

  # Why they are in the way, and what to do first: the console wakes none that is suspended, and powering one off loses its saved memory.
  def self.asleep_words(names)
    them = names.one? ? "it" : "them"
    "#{names.to_sentence} #{names.one? ? 'is' : 'are'} suspended, and this would turn #{them} on: power #{them} on in ESXi first"
  end

  # An instance's rows that Put it back is for. One that git or vSphere doesn't have is made or removed by a change of its own.
  def self.of(instance)
    return [] unless instance.in_git && instance.in_state

    instance.drift.reject { _1["stays"] || NEVER.include?(_1["change"]) }
  end
end
