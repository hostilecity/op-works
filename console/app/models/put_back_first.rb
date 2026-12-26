# What a change that stopped waits for, when its plan would have done more than it asked for (APPLY-MAIN; mockup
# put-back-refused.html): what differs in the tenant is put back first. In the console's words, from what the last plan found.
class PutBackFirst
  # nil for a change that isn't about this, or whose tenant is gone.
  def self.for(change)
    tenant = change.put_back_root && Tenant.current.find_by(key: change.put_back_root)
    new(change, tenant) if tenant
  end

  # Whether the tenant was put back after the change stopped.
  def self.done?(change) = ChangeRequest.exists?([ "kind = 'put_back' AND state = 'applied' AND root = ? AND updated_at > ?", change.put_back_root, change.updated_at ])

  attr_reader :tenant

  def initialize(change, tenant)
    @change = change
    @tenant = tenant
  end

  def done? = defined?(@done) ? @done : (@done = self.class.done?(@change))

  def now
    return "Nothing was done, and #{tenant.label} was put back since." if done?
    return "Nothing was done: #{changed.map(&:name).to_sentence} #{changed.one? ? 'was' : 'were'} changed outside the console." if changed.any?

    "Nothing was done: #{tenant.label} isn't as it should be."
  end

  # again: whether the change can be tried again, or is made again.
  def why(again:)
    after = again ? "try again" : "make the change again"
    done? ? "#{after.upcase_first}." : "Put #{changed.many? ? 'them' : 'it'} back first, then #{after}."
  end

  # The instance the button is on, or nil for its tenant's own page.
  def instance = (changed.first if changed.one? && tenant.drift.empty?)

  private

  def changed = (@changed ||= TenantDifferences.new(tenant).instances.select { |_, rows| rows.any? { _1["kind"] == "outside" } }.keys)
end
