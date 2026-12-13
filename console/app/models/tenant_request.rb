# Create a tenant (ACCESS-SEGMENTS, FR-6.7, ADR 0021, ADR 0023 point 3; mockup tenant-new.html): a name and a posture,
# the posture's next free VLAN ID and /28, and change 1, the tenants file with it added, which plans and applies the
# host root (its port group) and the network project (its VLAN device) under one approval. Allocated and proposed
# together under the request lock, so two requests can't take one VLAN, /28 or name.
#
# A legacy tenant is never converted (ADR 0023 point 2), so Create tenant takes a name, not a project. Its VM root is
# written later (TENANT-CREATE's Write its root); until then no VM can be requested into it.
#
# One tenant is created at a time: every tenant change writes the one tenants file, and each change holds the file
# (ChangeRequest's pending index), so a second tenant waits until the first is ready.
class TenantRequest
  include ActiveModel::Model

  attr_reader :name, :posture

  validate :creatable

  def initialize(name: nil, posture: nil)
    @name = name.to_s.strip
    @posture = posture.to_s
  end

  # Why no tenant can be created now, whatever the form says, or nil.
  def self.refusal
    if (busy = Tenant.networked.where.not(state: "ready").order(:id).first)
      return "Tenant #{busy.name} is being deleted: create one once it's gone." if busy.state == "deleting"
      return "Tenant #{busy.name} is still being created: create one tenant at a time."
    end
    if (open = ChangeRequest.pending.find_by(target_path: Generated::TenantsFile::PATH))
      return "Change ##{open.id} for the tenants file is still open."
    end

    nil
  end

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      tenant = Tenant.allocate!(name:, posture:)
      change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "tenant", title: "Create tenant #{name} (#{posture})", actor:,
                                      files: [ { "tenants" => { "tenant" => name, "step" => "create", "entries" => Tenant.file_entries } } ],
                                      audit: { "tenant" => name, "posture" => posture, "vlan" => tenant.vlan_id, "subnet" => tenant.cidr })
      tenant.update!(change_request: change)
      change
    end
  rescue ArgumentError => e # the posture's VLAN IDs or /28s are used up (Tenant.allocate!)
    errors.add(:base, "#{e.message.upcase_first}.")
    nil
  end

  # When another change took the tenants file between the check and the change (the database's pending index).
  def conflict_message = "Another tenant change was opened just now: open it from Activity, or try again."

  private

  # Checked again under the lock: nothing is remembered from the first check.
  def reset_checks = nil

  # ADR 0023 point 3's refusals. A legacy tenant of the same name is not one: fleet and legacy/fleet are two tenants. Until
  # VM-DNS-ZONE takes tenant_port_group out of the legacy roots, a legacy root would hand a new tenant of its name its
  # port group (TENANT-RENAME's spec), so that name waits, unless the new tenant is the one the root already names.
  def creatable
    reason = self.class.refusal
    return errors.add(:base, reason) if reason
    return errors.add(:name, "must be 1 to 24 lower-case letters, digits and hyphens, starting with a letter") unless Tenants::Roots::NAME.match?(name)
    return errors.add(:name, "is reserved") if Tenant::RESERVED.include?(name)
    return errors.add(:name, "is already a tenant's") if Tenant.exists?(key: name)
    if Tenant.current.exists?(key: Tenants::Roots.key_for(name, legacy: true))
      return errors.add(:name, "is a legacy tenant's, whose root still passes a tenant of that name its port group: it can be taken once VM-DNS-ZONE lands")
    end

    errors.add(:posture, "must be #{Tenants::POSTURES.to_sentence(two_words_connector: ' or ', last_word_connector: ', or ')}") unless Tenants::POSTURES.include?(posture)
  end
end
