# Create a tenant (ACCESS-SEGMENTS, TENANT-CREATE, FR-6.7, ADR 0021, ADR 0023 point 3; mockup tenant-new.html): a name
# and what will run in it, for each posture that asks for a rail with its next free VLAN ID and /28 (ADR 0026), and change 1: the tenants file with it added, and its own
# generated, empty root at tf-config/tenants/<name>/ (Generated::TenantRoot), which plans and applies the host root (its
# port group), the network project (its VLAN device) and the new root (no changes) under one approval. Allocated and
# proposed together under the request lock, so two requests can't take one VLAN, /28 or name.
#
# A legacy tenant is never converted (ADR 0023 point 2), so Create tenant takes a name, not a project, and a legacy
# tenant's name is free for a new tenant: fleet and legacy/fleet are two tenants, and only the new one has network
# objects. The legacy roots no longer look a tenant's port group up by their name (TENANT-CREATE's hand edit), so a new
# fleet never hands its port group to tf-config/projects/fleet.
#
# One tenant is created at a time: every tenant change writes the one tenants file, and each change holds the file
# (ChangeRequest's pending index), so a second tenant waits until the first is ready.
class TenantRequest
  include ActiveModel::Model

  attr_reader :name, :postures

  validate :creatable

  # Why each reserved name is reserved, as the form says it (mockup tenant-new.html).
  RESERVED_WHY = {
    "network" => "it's the root that holds the console's OPNsense rules",
    "host" => "it's the root that holds tenants' port groups",
    "legacy" => "legacy tenants' pages are under /tenants/legacy/",
    "new" => "it's Create tenant's own page, /tenants/new"
  }.freeze

  NAME_RULE = "Use lower-case letters, digits and hyphens, starting with a letter, 24 at most: for example fleet-db.".freeze

  # postures: a rail for each (ADR 0026), at least one.
  def initialize(name: nil, postures: nil)
    @name = name.to_s.strip
    @postures = Tenants::POSTURES & (asked = Array(postures).map(&:to_s).compact_blank)
    @unknown = asked - Tenants::POSTURES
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

    FirstRun.missing(:tenant)&.then { "#{_1.first}." } || state_bucket_refusal
  end

  # The same in the button's place on the list, or nil.
  def self.short_refusal
    if (busy = Tenant.networked.where.not(state: "ready").order(:id).first) then "Finish #{busy.state == 'deleting' ? 'deleting' : 'creating'} #{busy.name} first"
    elsif (open = ChangeRequest.pending.find_by(target_path: Generated::TenantsFile::PATH)) then "Finish change ##{open.id} first"
    elsif (missing = FirstRun.missing(:tenant)) then missing.first
    elsif state_bucket_refusal then "Set up the state bucket first"
    end
  end

  # A new tenant's state goes under tenants/<name>, so the state bucket integration must list tenants/ among its prefixes
  # (the owner widened the account's access to it, 2026-12-13), and name the bucket backend.tf writes. Write its root
  # (TenantRootRequest) is refused the same way.
  def self.state_bucket_refusal
    settings = Integration.for("state_bucket").settings
    return "The state bucket integration isn't set up: set it up in Settings, Integrations, first." if settings["bucket"].blank?
    return nil if Integrations::Checks::StateBucket.prefixes(settings).include?(Integrations::Checks::StateBucket::TENANTS_PREFIX)

    "The state bucket integration doesn't list #{Integrations::Checks::StateBucket::TENANTS_PREFIX} among its prefixes, so a new tenant's state can't be written: " \
      "give its service account tenants/ too, then add the prefix in Settings, Integrations, and test it."
  end

  # Why a posture has no room (no free VLAN ID or /28), for its radio and the form's error, or nil.
  def self.full(posture)
    return nil if Tenant.next_free(posture)

    settings = Tenants.posture_for(posture)
    others = (Tenants::POSTURES - [ posture ]).join(" or ")
    taken = Tenant.vlan_free?(settings) ? "every /28 in #{settings.pool}/#{settings.pool.prefix}" : "every VLAN ID in #{settings.vlans.first}–#{settings.vlans.last}"
    "#{posture.capitalize} is full: #{taken} is taken. Delete a tenant first, or choose #{others}."
  end

  # The current legacy tenant with this name, if any: allowed, and the form says so.
  def legacy_namesake = name.present? ? Tenant.current.find_by(key: Tenants::Roots.key_for(name, legacy: true)) : nil

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      tenant = Tenant.allocate_rails!(name:, postures:)
      bucket = Integration.for("state_bucket").settings.fetch("bucket")
      files = [ { "tenants" => { "tenant" => name, "step" => "create", "entries" => Tenant.file_entries } },
                *Generated::TenantRoot.entries(tenant: name, bucket:, rails: postures) ]
      change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "tenant", title: "Create tenant #{name} (#{TenantRail.words(postures)})", actor:, files:,
                                      audit: { "tenant" => name, "posture" => postures.to_sentence, "vlan" => tenant.all_rails.map(&:vlan_id).then { _1.one? ? _1.first : _1.to_sentence },
                                               "subnet" => tenant.all_rails.map(&:cidr).to_sentence, "root" => tenant.root })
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

  # ADR 0023 point 3's refusals. A legacy tenant of the same name is not one: fleet and legacy/fleet are two tenants.
  # A refusal of the name shows under its field, of the posture under the postures.
  def creatable
    reason = self.class.refusal
    return errors.add(:base, reason) if reason
    return errors.add(:name, NAME_RULE) unless Tenants::Roots::NAME.match?(name)
    return errors.add(:name, reserved_message) if Tenant.reserved?(name)
    return errors.add(:name, "#{name} is reserved: names ending in -public, -protected or -private are kept for tenants' networks.") if Tenant.like_a_rail?(name)
    if (taken = Tenant.find_by(key: name))
      return errors.add(:name, "#{name} is a tenant already (#{taken.state.humanize(capitalize: false)}). A new name can match a legacy tenant's, never another new tenant's.")
    end
    return errors.add(:postures, "Choose what will run here.") if postures.empty? || @unknown.any?

    postures.filter_map { self.class.full(_1) }.each { errors.add(:postures, _1) }
  end

  def reserved_message
    why = RESERVED_WHY[name] || "names starting #{Tenant::RESERVED_PREFIX} are kept apart from legacy tenants (Ansible's group for legacy/<name> is tenant_legacy_<name>)"
    others = (Tenant::RESERVED - [ name ]).to_sentence(two_words_connector: " and ", last_word_connector: " and ")
    "#{name} is reserved: #{why}. #{others} are reserved too."
  end
end
