# Write its root (TENANT-CREATE, ADR 0023 point 7; mockup tenant.html): for a new tenant whose first change didn't write
# its own root, one made before TENANT-CREATE or mapped from an ADR 0021 tenant by TENANT-RENAME. One change (kind tenant,
# step root) with only the three generated files of tf-config/tenants/<name>/ (Generated::TenantRoot). Its plan covers
# that root alone and must show no changes; its apply writes the root's first, empty state, and the tenant then takes
# VMs (root_written). Until then Request VM and moves into it are refused.
class TenantRootRequest
  include ActiveModel::Model

  attr_reader :tenant

  validate :writable

  def initialize(tenant:)
    @tenant = tenant
    super()
  end

  # Whether its page offers it: a ready new tenant whose root isn't written.
  def offered? = !tenant.legacy? && tenant.ready? && !tenant.root_written?

  # The change writing it now (open, or merged and not applied), or nil.
  def pending = tenant.root_change_request&.then { _1.pending? ? _1 : nil }

  # Why it can't be written now, or nil. Shown in place of the button.
  def refusal
    return "Tenant #{tenant.label} is a legacy tenant: its root is tf-config/projects/#{tenant.name}, written by hand." if tenant.legacy?
    return "Tenant #{tenant.name}'s root is written already." if tenant.root_written?
    return "Tenant #{tenant.name} isn't ready (#{tenant.state.humanize(capitalize: false)}): its root is written once it is." unless tenant.ready?
    return "Change ##{pending.id} is writing tenant #{tenant.name}'s root: approve it, or Plan again it, from its page." if pending

    TenantRequest.state_bucket_refusal
  end

  # Under the request lock, checked again there. Returns the change.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      bucket = Integration.for("state_bucket").settings.fetch("bucket")
      change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "tenant", title: "Write tenant #{tenant.name}'s root", actor:,
                                      files: Generated::TenantRoot::FILES.map { { "tenant_root" => { "tenant" => tenant.key, "file" => _1, "bucket" => bucket } } },
                                      audit: { "tenant" => tenant.key, "root" => tenant.root })
      tenant.update!(root_change_request: change)
      change
    end
  end

  def conflict_message = "Another change for tenant #{tenant.name}'s root was opened just now: open it from Activity."

  private

  def reset_checks = tenant.reload

  def writable
    reason = refusal and errors.add(:base, reason)
  end
end
