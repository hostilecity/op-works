# Create a tenant (ACCESS-SEGMENTS, FR-6.7, ADR 0021; mockup tenant-new.html): a project already in config/console.yml
# gets a posture, the posture's next free VLAN ID and /28, and change 1, the tenants file with it added, which plans and
# applies the host root (its port group) and the network project (its VLAN device) under one approval. Allocated and
# proposed together under the request lock, so two requests can't take one VLAN, /28 or project.
#
# One tenant is created at a time: every tenant change writes the one tenants file, and each change holds the file
# (ChangeRequest's pending index), so a second tenant waits until the first is ready.
class TenantRequest
  include ActiveModel::Model

  attr_reader :project, :posture

  validate :creatable

  def initialize(project: nil, posture: nil)
    @project = project.to_s
    @posture = posture.to_s
  end

  # Projects in config/console.yml with no tenant yet: legacy.
  def self.projects = Projects.vm - Tenant.pluck(:project)

  # Why no tenant can be created now, whatever the form says, or nil.
  def self.refusal
    if (busy = Tenant.where.not(state: "ready").order(:id).first)
      return "Tenant #{busy.project} is being deleted: create one once it's gone." if busy.state == "deleting"
      return "Tenant #{busy.project} is still being created: create one tenant at a time."
    end
    if (open = ChangeRequest.pending.find_by(target_path: Generated::TenantsFile::PATH))
      return "Change ##{open.id} for the tenants file is still open."
    end

    nil
  end

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      tenant = Tenant.allocate!(project:, posture:)
      change = ChangeRequest.propose!(project: Projects::NETWORK, kind: "tenant", title: "Create tenant #{project} (#{posture})", actor:,
                                      files: [ { "tenants" => { "project" => project, "step" => "create", "entries" => Tenant.file_entries } } ],
                                      audit: { "tenant" => project, "posture" => posture, "vlan" => tenant.vlan_id, "subnet" => tenant.cidr })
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

  def creatable
    reason = self.class.refusal
    return errors.add(:base, reason) if reason
    return errors.add(:project, "isn't a project in config/console.yml") unless Projects.vm.include?(project)
    return errors.add(:project, "has a tenant already") if Tenant.exists?(project:)

    errors.add(:posture, "must be #{Tenants::POSTURES.to_sentence(two_words_connector: ' or ', last_word_connector: ', or ')}") unless Tenants::POSTURES.include?(posture)
  end
end
