# A tenant (FR-6.7, FR-S.7, ADR 0021, ADR 0023): a group of VMs with its own Terraform root and state. Two kinds, one
# table (TENANT-RENAME):
#
# - legacy: the four former projects (homealert, fleet, shadetree, platform), keyed legacy/<name>, with their roots
#   where they were (tf-config/projects/<name>, state projects/<name>). Never converted, never given a VLAN: their VMs
#   move out one at a time, and an emptied one is deleted (deleted_at set, so its history keeps its name).
# - new: keyed by its name, with its VLAN, /28 and posture behind OPNsense, and its own root at tf-config/tenants/<name>
#   (root_written once that root's generated files are on main, TENANT-CREATE). A new tenant may share a legacy
#   tenant's name: fleet and legacy/fleet are two tenants.
#
# A new tenant is made by TenantRequest with its first change (change_request), holding its VLAN and /28 (state
# creating), and removed if that change is closed unmerged (release!). Once change 1 is applied (the port group, then
# the VLAN device), the worker assigns its interface in OPNsense (Runs::TenantAssignJob), records the device and
# identifier, and proposes change 2 (assign_change_request), the tenants file with its interface set. If OPNsense
# refuses the assignment, the tenant waits for the owner to make it by hand (awaiting_assignment, with note saying why)
# and for the worker to verify it. Change 2 applied, the tenant is ready.
#
# Its own root (TENANT-CREATE, ADR 0023 point 3): change 1 also writes tf-config/tenants/<name>/'s four generated files
# (Generated::TenantRoot), planned and applied first, with no changes, so the root's first, empty state is written; then
# root_written. A tenant made before TENANT-CREATE (or mapped from an ADR 0021 tenant by TENANT-RENAME) writes it with
# Write its root (TenantRootRequest), a change of its own (root_change_request). Its deletion's last change deletes the
# four files again, once the worker has found its state empty (root_resources, root_checked_at).
#
# A legacy tenant emptied of its VMs is deleted (LEGACY-TENANT-DELETE, ADR 0023 point 3; LegacyTenantDeletion): one
# change (kind tenant_root, delete_change_request) removes its whole root folder, and once it's merged the row is
# marked deleted (deleted_at), never removed, so its runs, changes and audit entries keep its name and Legacy tag. Each
# worker plan of a legacy root records what its Delete card needs, since the web app has no checkout: its state's
# managed resources (root_resources, read under the root's lock), its folder's files (root_files), the tenants whose
# port group its providers.tf passes (root_port_groups), when, and which plan (root_check_run).
class Tenant < ApplicationRecord
  STATES = %w[creating awaiting_assignment ready deleting].freeze
  ASSIGN_STEPS = %w[assign verify].freeze
  # Names no tenant may take (ADR 0023 point 3): the URL's legacy/ and new, and the system roots. Nor may one start
  # with legacy-: Ansible's group for legacy/fleet is tenant_legacy_fleet, which a new tenant legacy-fleet would share.
  RESERVED = %w[legacy network host new].freeze
  RESERVED_PREFIX = "legacy-".freeze
  # Nor may a new one end as a rail's posture does: payments-public's network would have the name of payments/public's
  # (t_payments_public, TenantRail). Asked only of one being made: no name that is there may stop being valid.
  RESERVED_SUFFIX = /-(?:#{Tenants::POSTURES.join('|')})\z/
  # The four former projects (TENANT-RENAME): the legacy tenants every console has, made by the rename's migration on
  # an existing database and by db/seeds.rb on a new one.
  LEGACY_NAMES = %w[homealert fleet shadetree platform].freeze
  # The network columns a legacy tenant never has.
  NETWORK_COLUMNS = %w[posture vlan_id subnet state vlan_device interface_identifier].freeze

  # Its networks' rows (TenantRail). Those of a tenant with rails of its own (railed) are what counts; the one of any other
  # follows the tenant's columns.
  has_many :rails, class_name: "TenantRail", dependent: nil, inverse_of: false # the database deletes them with it
  belongs_to :change_request, optional: true
  belongs_to :assign_change_request, class_name: "ChangeRequest", optional: true
  # The change its deletion is on now (TenantDeletion): step drop, then remove.
  belongs_to :delete_change_request, class_name: "ChangeRequest", optional: true
  # Write its root's change (TenantRootRequest), for a tenant whose first change didn't write it.
  belongs_to :root_change_request, class_name: "ChangeRequest", optional: true
  # The plan run that last read a legacy root for its Delete card (LEGACY-TENANT-DELETE).
  belongs_to :root_check_run, class_name: "Run", optional: true

  validates :name, format: { with: Tenants::Roots::NAME, message: "must be 1 to 24 lower-case letters, digits and hyphens, starting with a letter" }
  validates :key, uniqueness: true
  validate :shaped_by_its_kind
  validate(on: :create) { errors.add(:name, "is reserved: it ends as a tenant's network does") if !legacy? && self.class.like_a_rail?(name) }

  after_save { TenantRail.fill_in!(only: id) if !legacy? && !railed? && saved_changes.keys.intersect?(TenantRail::COLUMNS) }

  # A tenant made later under its name never gets its deploy key (SSH-KEYS).
  after_destroy { SshKey.where(kind: "deploy", tenant: key).delete_all }

  # Not deleted: every new tenant, and the legacy tenants not yet emptied and deleted.
  scope :current, -> { where(deleted_at: nil) }
  # Legacy tenants deleted once emptied (LEGACY-TENANT-DELETE): Tenants lists them under Show deleted.
  scope :deleted, -> { where.not(deleted_at: nil) }
  # New tenants: the ones with a VLAN, a /28 and a posture.
  scope :networked, -> { where(legacy: false) }
  # New tenants first, then legacy ones, each by name (mockup tenants.html).
  scope :ordered, -> { order(:legacy, :name) }

  def self.reserved?(name) = RESERVED.include?(name) || name.to_s.start_with?(RESERVED_PREFIX)

  def self.like_a_rail?(name) = name.to_s.match?(RESERVED_SUFFIX)

  # The legacy tenants a new database starts with (LEGACY-TENANT-DELETE): the four former projects, less those deleted
  # once emptied. config/console.yml's deleted_legacy_tenants, which ships in the image, names those, added by the owner
  # in a pull request after each deletion; where there's a checkout (development, CI), a root folder gone from it counts
  # too. repo: the repository's top directory.
  def self.legacy_names(repo: Rails.root.join(".."), console: Rails.configuration.x.console)
    deleted = Array(console[:deleted_legacy_tenants]).map(&:to_s)
    names = LEGACY_NAMES - deleted
    return names unless repo.join("tf-config").directory?

    names.select { repo.join(Tenants::Roots.path(Tenants::Roots.key_for(_1, legacy: true))).directory? }
  end

  # Makes the legacy tenants' rows as the rename's migration leaves them, for db/seeds.rb (a database loaded from
  # schema.rb has no rows), on a database that has no legacy row yet, in one transaction under a lock of its own: rows
  # are made once, so a deleted legacy tenant is never made again (LEGACY-TENANT-DELETE). Returns the rows it made.
  def self.ensure_legacy!(names = legacy_names)
    transaction do
      connection.execute(sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "tenants.ensure_legacy" ]))
      next [] if exists?(legacy: true)

      names.map { legacy_row!(_1) }
    end
  end

  # A legacy tenant's row, made when there's none with its key; a deleted one is found, and stays deleted.
  def self.legacy_row!(name)
    key = Tenants::Roots.key_for(name, legacy: true)
    find_or_create_by!(key:) do |tenant|
      tenant.assign_attributes(name:, legacy: true, root: Tenants::Roots.path(key), state_prefix: Tenants::Roots.state_prefix(key), root_written: true)
    end
  end

  # A key's tenant, or nil (any string, checked first).
  def self.by_key(key) = Tenants::Roots::KEY.match?(key.to_s) ? find_by(key: key.to_s) : nil

  # A new tenant's row as TenantRequest makes it: its root and state prefix follow from its name.
  def self.new_tenant(name:, **attributes)
    new(name:, key: name, legacy: false, root: Tenants::Roots.path(name), state_prefix: Tenants::Roots.state_prefix(name), **attributes)
  end

  # Holds the posture's next free VLAN ID and /28 for a new tenant called name, under the request lock, in a creating
  # row. Inside the caller's transaction when there is one (RequestLock.hold), so the row and its change request are made
  # together.
  def self.allocate!(name:, posture:)
    transaction do
      RequestLock.take
      raise ArgumentError, "tenant #{name} already exists" if exists?(key: name)

      vlan, subnet = take!(posture)
      new_tenant(name:, posture:, vlan_id: vlan, subnet: Tenants.cidr(subnet), state: "creating").tap(&:save!)
    end
  end

  # The same for a tenant with a rail of each of these postures, each its own (ADR 0026): all or none.
  def self.allocate_rails!(name:, postures:)
    transaction do
      RequestLock.take
      raise ArgumentError, "tenant #{name} already exists" if exists?(key: name)

      found = postures.sort_by { Tenants::POSTURES.index(_1) }.map do |posture|
        vlan, subnet = take!(posture)
        { key: "#{name}/#{posture}", posture:, vlan_id: vlan, subnet: Tenants.cidr(subnet), state: "creating" }
      end
      new_tenant(name:, railed: true, **found.first.except(:key)).tap do |tenant|
        tenant.save!
        found.each { tenant.rails.create!(_1) }
      end
    end
  end

  # A rail of this posture for a tenant that is there (RailAddition), under the request lock. One that had its own columns
  # alone has rows from here on, until it has that one rail again (forget_rail!).
  def add_rail!(posture)
    transaction do
      RequestLock.take
      vlan, subnet = self.class.send(:take!, posture)
      own_rails!
      rails.create!(key: "#{name}/#{posture}", posture:, vlan_id: vlan, subnet: Tenants.cidr(subnet), state: "creating")
    end
  end

  # A rail that is gone, or was never made. What is left counts.
  def forget_rail!(rail)
    transaction do
      rails.find { _1.id == rail.id }.destroy!
      rails.reset
      mirror_rails!
      update!(railed: false, **bare_rail.attributes.slice(*TenantRail::PROGRESS)) if rails.one? && bare_rail
    end
  end

  # The posture's next free VLAN ID and /28 now, without holding them, for Create tenant's "What this creates"
  # (mockup tenant-new.html): [vlan, subnet], or nil when either is used up. allocate! takes them under the lock.
  def self.next_free(posture)
    vlan, subnet = free_in(Tenants.posture_for(posture))
    [ vlan, subnet ] if vlan && subnet
  end

  def self.take!(posture)
    settings = Tenants.posture_for(posture)
    vlan, subnet = free_in(settings)
    vlan or raise ArgumentError, "every #{posture} VLAN ID (#{settings.vlans.first}-#{settings.vlans.last}) is taken"
    subnet or raise ArgumentError, "#{settings.pool}/#{settings.pool.prefix} has no free /28"
    [ vlan, subnet ]
  end
  private_class_method :take!

  def self.free_in(settings)
    vlan = (settings.vlans.to_a - where(vlan_id: settings.vlans).pluck(:vlan_id) - TenantRail.where(vlan_id: settings.vlans).pluck(:vlan_id)).first
    taken = (where.not(subnet: nil).pluck(:subnet) + TenantRail.pluck(:subnet)).to_set { Tenants.cidr(_1, _1.prefix) }
    [ vlan, settings.subnets.find { !taken.include?(Tenants.cidr(_1)) } ]
  end
  private_class_method :free_in

  # Whether the posture (Tenants::Posture) has a VLAN ID left, whatever its /28s.
  def self.vlan_free?(settings) = free_in(settings).first.present?

  # The tenants file's entries for every tenant held now: the ones on main, and the one being created. Only one tenant is
  # created at a time (TenantRequest), so no other change's tenant is in them. A rail that isn't ready beside others that are
  # has no interface in them, whatever OPNsense gave it, but in the change that adds its rules (with: its tenant). One on its
  # way out is as main has it, or not there (RailDrop): a change of another tenant's neither goes ahead of its drop nor undoes it.
  def self.file_entries(with: nil, of: networked)
    held = of.includes(:rails).flat_map(&:all_rails)
    leaving = of.flat_map { |tenant| tenant.ready? ? tenant.dropping_rails : [] }.map(&:key)
    main = leaving.any? ? main_file.index_by { Generated::TenantsFile.key_of(_1) } : {}
    Generated::TenantsFile.of(held.reject { leaving.include?(_1.key) && !main.key?(_1.key) }).entries.map do |entry|
      next entry.stringify_keys.merge("interface" => main.dig(entry[:key] || entry[:tenant], "interface")) if leaving.include?(entry[:key] || entry[:tenant])

      entry[:interface] = nil if entry[:key] && entry[:tenant] != with&.key && !rails_on_main.include?(entry[:key])
      entry.stringify_keys
    end
  end

  # The keys of the rails whose rules are on main.
  def self.rails_on_main = TenantRail.where(state: "ready").pluck(:key)

  # A tenant change closed unmerged (rejected, or failed for good): a tenant it was creating holds nothing on main, so
  # its row goes and its VLAN ID and /28 are free again. A tenant whose interface was assigned stays: OPNsense has it.
  # Either way, its pull request is closed on GitHub by a worker run, as any change's closed unmerged is
  # (ChangeRequest#close_pull!, from reject! and failed!; CHANGE-PR-CLEANUP).
  def self.release!(change)
    return 0 unless change.kind == "tenant" && !change.merged?
    return release_rail!(change) if change.tenant_rail
    return 0 unless change.tenant_step == "create"

    where(change_request_id: change.id, state: "creating", interface_identifier: nil).destroy_all.size
  end

  # The same for one rail: one that was being added isn't there, and one that was to be dropped stays, with its rules.
  def self.release_rail!(change)
    rail = TenantRail.where(change_request_id: change.id).or(TenantRail.where(drop_change_request_id: change.id)).first or return 0
    tenant = networked.find(rail.tenant_id)
    case change.tenant_step
    when "create" then rail.interface_identifier.nil? && rail.change_request_id == change.id ? tenant.forget_rail!(rail) : (return 0)
    when "drop" then tenant.write_rail!(rail, state: tenant.main_entry(rail)&.fetch("interface", nil) ? "ready" : rail.note.present? ? "awaiting_assignment" : "creating", drop_change_request_id: nil)
    else return 0 # its interface is gone already: it is dropped again from here (RailDrop)
    end
    1
  end
  private_class_method :release_rail!

  # Whether instance's network card is on a tenant's port group, as main has it (ADR 0021 section 4): main's instance file
  # names the tenant's port group, as its root's last plan read it (Instance#network), or the change merged since then
  # says so (requested there, or moved by writing the generated file again).
  def self.placed?(instance, last: ChangeRequest.last_merged(instance))
    instance.network == Generated::InstanceFile::TENANT || ChangeRequest.generated_values(instance, last:)&.fetch("network", nil) == Generated::InstanceFile::TENANT
  end

  # Those of instances placed in their tenants, with one query for their last merged changes.
  def self.placed_among(instances)
    instances = instances.to_a
    last = ChangeRequest.merged_newest_first.where(target_path: instances.filter_map(&:instance_file)).to_a.uniq(&:target_path).index_by(&:target_path)
    instances.select { placed?(_1, last: last[_1.instance_file]) }
  end

  # The name, with (Legacy) for a legacy tenant: how it shows in words wherever a tag can't (titles, the audit log).
  def label = Tenants::Roots.label(key)

  def audit_label = "Tenant #{label}"

  # The tenant whose port group a legacy tenant's VMs placed in a tenant are on: the new tenant of its name, which an
  # ADR 0021 tenant became (TENANT-RENAME). Its own self for a new tenant.
  def network_tenant = legacy? ? self.class.current.networked.find_by(key: name) : self

  # Its rails (ADR 0026), Public, Protected, then Private: its own, or the one that its columns say. A legacy tenant's is the
  # new tenant's of its name.
  def all_rails
    return [ TenantRail.new(tenant_id: id, key: name, **attributes.slice(*NETWORK_COLUMNS, *TenantRail::PROGRESS)) ] unless railed?

    rails.sort_by { Tenants::POSTURES.index(_1.posture) }
  end

  # The first, which is all there is of a tenant with one.
  def rail = all_rails.first

  def several_rails? = railed? && rails.size > 1

  # The rail an instance of its is on, by the posture that its file names; the first of a tenant with one.
  def rail_of(instance) = rail_for(instance.rail)

  # A file from before it had several names none: that is the rail with the tenant's name.
  def rail_for(posture)
    return rail unless several_rails?

    posture.blank? ? bare_rail : all_rails.find { _1.posture == posture.to_s }
  end

  # The rail it had before it could have several, while it is there.
  def bare_rail = all_rails.find { !_1.long_key? }

  # The posture of the rail that a file names by its key, or doesn't name.
  def posture_of(key) = key.to_s.include?("/") ? key.split("/").last : (bare_rail || self).posture

  def dropping_rails = several_rails? ? all_rails.select(&:dropping?) : []

  def ready_rails = all_rails.select(&:ready?)

  # Its postures in words: Public, protected and private.
  def postures = all_rails.map(&:posture)

  # Changes how far a rail is (TenantRail::PROGRESS): its row and what the tenant's own columns say with it, or of a tenant
  # without rails of its own, those alone. It is as ready as its readiest rail, so one that is stuck stops nothing.
  def write_rail!(rail, **changes)
    return update!(changes) unless railed?

    transaction do
      rails.find { _1.id == rail.id }.update!(changes)
      mirror_rails!
    end
  end

  # The subnet, with its prefix (the cidr column's IPAddr).
  def network = subnet

  delegate :gateway, :gateway_cidr, :pool_range, :cidr, :interface_name, :alias_name, to: :rail

  def ready? = state == "ready"

  def deleted? = deleted_at.present?

  # A legacy tenant's deletion merged (LEGACY-TENANT-DELETE): its root folder is gone from main. The row stays, marked
  # deleted with the change that did it, so its history keeps its name and Legacy tag.
  def legacy_deleted!(change)
    raise ArgumentError, "#{key} isn't a legacy tenant's deletion's to mark" unless legacy? && change.kind == "tenant_root" && change.root == key

    update!(deleted_at: deleted_at || Time.current, delete_change_request: change)
  end

  # The tenant keys whose VMs may be on this tenant's port group: its own, and the legacy tenant of its name, whose root
  # still passes it that port group when it was an ADR 0021 tenant (TENANT-RENAME's mapping).
  def placement_keys = [ key, Tenants::Roots.key_for(name, legacy: true) ]

  # Its VMs, as main has them, and those on their way: requests and moves not applied yet, each VM counted once (a
  # change merged but not applied is already on main). At most Tenants::VM_ADDRESSES, the /28's addresses left for VMs.
  # A mapped tenant counts the VMs its legacy namesake still holds on its port group.
  def vm_count = held_by.values.sum(&:size)

  # The names of each rail's, by posture.
  def held_by
    placed = self.class.placed_among(Instance.current.where(tenant: placement_keys)).to_h { [ _1.name, rail_of(_1)&.posture ] }
    coming = ChangeRequest.pending.where(root: placement_keys, kind: %w[request move]).to_h { [ _1.instance_name, rail_for(_1.rail)&.posture ] }
    coming.merge(placed).group_by(&:last).transform_values { |all| all.map(&:first) }
  end

  # Those of its instances that may be on any of its rails, by name: [ those that a plan saw without telling their network or their
  # rail, so another says no more; those to come, with a request or a move merged since the last plan of its root began ].
  def unread_instances
    here = Instance.current.where(tenant: key).to_a
    lost = here.select { _1.network.blank? } + self.class.placed_among(Instance.current.where(tenant: placement_keys)).select { rail_of(_1).nil? }
    read = Run.where(job_type: "plan", root: key, state: "succeeded").maximum(:started_at)
    since = ChangeRequest.merged_newest_first.where(root: key, kind: %w[request move retire])
    since = since.where(merged_at: read..) if read
    new = since.to_a.uniq(&:instance_name).reject { |change| change.kind == "retire" || change.pending? || here.any? { _1.name == change.instance_name && _1.observed_at&.after?(change.merged_at) && _1.network.present? } }
    seen, unseen = lost.uniq.partition(&:observed_at)
    [ seen.map(&:name).sort, (unseen.map(&:name) + new.map(&:instance_name)).uniq.sort ]
  end

  # Whether nothing more fits: on this rail, or on any that is ready.
  def full?(rail = nil)
    return vm_count >= Tenants::VM_ADDRESSES unless several_rails?

    held = held_by
    (rail ? [ rail ] : ready_rails).all? { held.fetch(_1.posture, []).size >= Tenants::VM_ADDRESSES }
  end

  # Whether its root's files are on main: written by a change applied (root_written), or by one merged whose apply
  # stopped, or was superseded by this deletion, before it finished. Its deletion's last change deletes them then.
  def root_on_main? = root_written? || [ change_request, root_change_request ].compact.any? { _1.writes_root? && _1.merged? }

  # Its root's files written and applied: the change's last root applied (Runs::ApplyJob).
  def root_written!(change)
    return false unless change.writes_root? && change.tenant_key == key

    update!(root_written: true)
  end

  # The assignment run of the rails that have no interface yet, one after another, its first try or another (Try again: after an error, or once the owner has granted the key's
  # privilege), or its check of an assignment the owner made by hand (verify, with the optN OPNsense gave it). Only
  # after change 1 is applied, for a tenant not ready, and one at a time. Returns the run, or nil when it can't start now.
  # Raises Runs::Refused for an interface that isn't an optN.
  def start_assignment!(actor:, step: "assign", interface: nil, rail: nil)
    raise ArgumentError, "#{step} isn't an assignment step" unless ASSIGN_STEPS.include?(step)

    self.class.transaction do
      lock!
      next nil unless assignable?(step, rail)

      Runs.start!(job_type: "tenant_assign", parameters: { tenant: key, step:, interface: (interface if step == "verify"), rail: rail&.posture }.compact, actor:)
    end
  end

  # rail: the one to assign, or nil for each that waits.
  def assignable?(step = "assign", rail = nil)
    return false if assigning?
    return change_request&.applied? && (step == "verify" ? state == "awaiting_assignment" : %w[creating awaiting_assignment].include?(state)) unless several_rails?

    waiting = (rail ? [ rail ] : waiting_rails).select { laid?(_1) }
    (step == "verify" ? waiting.one? && waiting.first.state == "awaiting_assignment" : waiting.any? { %w[creating awaiting_assignment].include?(_1.state) }) && rules_refusal.nil?
  end

  # Whether its network is there for OPNsense to take: the change that made it is applied.
  def laid?(rail) = (rail.change_request || change_request)&.applied? || false

  # Those that a run may assign, or go on to the rules of.
  def rails_to_assign = all_rails.select { |rail| !rail.ready? && !rail.dropping? && laid?(rail) }

  # The rails that aren't ready and that no open change makes so.
  def waiting_rails = state == "deleting" ? [] : all_rails.select { |rail| !rail.ready? && !rail.dropping? && !assigning? && [ rail.change_request, rail.assign_change_request ].none? { _1&.pending? } }

  # Those beside others that are ready: the tenant goes on without them (rails-half.html).
  def stuck_rails = several_rails? && ready? ? all_rails.reject(&:ready?) : []

  # What a rail's rules wait for, once others are ready: the change of the tenants file, or of its own rules, that is open.
  def rules_refusal
    open = ChangeRequest.pending.find_by(target_path: Generated::TenantsFile::PATH) || (ChangeRequest.pending_tenant_access(key) if ready_rails.any?) ||
           all_rails.filter_map { _1.assign_change_request unless _1.ready? }.find { _1.failed? && _1.plan_again? && (_1.merged? || _1.merge_unknown?) }
    "Change ##{open.id} comes first." if open
  end

  def assigning? = Run.where(job_type: "tenant_assign", root: key, state: %w[queued running]).exists?

  def unassigning? = Run.where(job_type: "tenant_unassign", root: key, state: %w[queued running]).exists?

  # What waits for the owner while it is made or deleted, as its page offers it (and Tenants says it).
  # Try again: its first change is applied, no assignment runs, and the last one failed.
  def assignment_failed? = state == "creating" && assignable?("assign") && last_run_failed?("tenant_assign")

  # Its change was closed unmerged: nothing goes on by itself, and Clear is what is left. Not one that can still be planned
  # again: that goes on from the change's page, which the bell and Tenants lead to.
  def creation_stopped? = state == "creating" && !assigning? && (assign_change_request || change_request)&.then { !_1.pending? && !_1.applied? && !_1.plan_again? } == true

  # Ready, but its root isn't written, and no change that writes it is open or can go on (Write its root, on its page).
  def unprepared? = !legacy? && ready? && !root_written? && !root_change_request&.then { _1.pending? || _1.plan_again? }

  # OPNsense refused the unassignment, which the owner makes by hand (ACCESS-SEGMENTS part 5).
  def unassign_by_hand? = state == "deleting" && deletion_step == :unassign && note.present? && !unassigning?

  # Nothing of its deletion runs or waits: its change was closed unmerged, or the unassignment failed. Continue deleting.
  def deletion_stopped? = state == "deleting" && !unassigning? && !delete_change_request&.pending?

  def last_run_failed?(job_type) = Run.where(job_type:, root: key).order(:id).last&.failed? || false

  # Deleting (ACCESS-SEGMENTS part 5; TenantDeletion starts it). Its entries in the tenants file as main has it, one for each
  # rail: the last merged tenant change's, or none when main never held it.
  def main_entries = self.class.main_file.select { _1["tenant"] == key }

  # One rail's.
  def main_entry(rail) = main_entries.find { Generated::TenantsFile.key_of(_1) == rail.key }

  # Every tenant's.
  def self.main_file = ChangeRequest.merged_newest_first.where(kind: "tenant").where("files -> 0 ? 'tenants'").first&.files&.first&.dig("tenants", "entries").to_a

  # The interfaces that main has rules on.
  def main_interfaces = main_entries.sort_by { Tenants::POSTURES.index(_1["posture"]).to_i }.filter_map { _1["interface"] }

  # The next step its deletion takes, by what main and OPNsense still hold: :drop while main sets its interface,
  # :unassign while OPNsense may still have it assigned, :remove while main holds it, then :clear. :retry while its own
  # drop or remove change is merged but not applied (its apply stopped part way): only Plan again on that change goes
  # on, since main already says what OPNsense and ESXi may not have yet (review of #232).
  def deletion_step
    return :retry if delete_change_request&.then { _1.failed? && _1.merged? }

    entries = main_entries
    return :clear if entries.empty?
    return :drop if entries.any? { _1["interface"] }

    all_rails.all?(&:unassigned_at) ? :remove : :unassign
  end

  # Takes the next step of its deletion, in the caller's transaction: proposes the drop or remove change, starts the
  # unassignment run, or, with nothing left on main, closes its changes' open pull requests and goes. Returns the change
  # or run, or :cleared.
  def advance_deletion!(actor:)
    raise ArgumentError, "#{key} isn't being deleted" unless state == "deleting"

    case deletion_step
    when :drop then propose_deletion!(actor:, step: "drop", title: "Tenant #{name}: remove its rules from #{main_interfaces.to_sentence}")
    when :unassign then Runs.start!(job_type: "tenant_unassign", parameters: { tenant: key, step: "unassign" }, actor:)
    when :remove then propose_deletion!(actor:, step: "remove", title: "Delete tenant #{name}: its #{several_rails? ? 'VLAN devices and port groups' : 'VLAN device and port group'}#{' and its root' if root_on_main?}")
    when :clear then clear!(actor:)
    else raise ArgumentError, "change ##{delete_change_request_id} is merged but not applied: Plan again it"
    end
  end

  # From here on it takes nothing, on any rail.
  def delete_rails!
    rails.each { _1.update!(state: "deleting", note: nil) } if railed?
    update!(state: "deleting", note: nil)
  end

  # The volumes that retired instances left in it. Its deletion's last step waits for them (Tenants::Roots.deleting).
  def volumes_left = Volume.current.where(tenant: key).order(:name, :path)

  # The rail whose interface OPNsense still has, first: they are unassigned one after another.
  def rail_to_unassign = all_rails.find { _1.unassigned_at.nil? } || rail

  # Its interface is gone from OPNsense (the unassignment run, or the owner's hand step it checked).
  def unassigned!(rail = self.rail) = write_rail!(rail, unassigned_at: Time.current, interface_identifier: nil, note: nil)

  # OPNsense refused the assignment: the owner makes it by hand, as the tenant's page shows, and the worker verifies it.
  def await_assignment!(note, rail: self.rail) = write_rail!(rail, state: "awaiting_assignment", note: note.to_s.first(1000))

  # The worker assigned the interface, or verified the owner's: what OPNsense named it. note: what the worker couldn't
  # check, kept once the tenant is ready.
  def assigned!(device:, identifier:, note: nil, rail: self.rail) = write_rail!(rail, state: "creating", vlan_device: device, interface_identifier: identifier, note:)

  # Its change that adds their rules is applied (Runs::ApplyJob). Returns those it made ready.
  def rails_ready!(change)
    all_rails.select { _1.assign_change_request_id == change.id && _1.interface_identifier.present? && !_1.ready? }.each { write_rail!(_1, state: "ready") }
  end

  # The files of a deletion step: the tenants file, with every other tenant as it is, and this one without its interface
  # (drop) or left out (remove); and for remove, the deletion of its root's four files, when they're on main.
  def deletion_files(step)
    tenants = { "tenants" => { "tenant" => key, "step" => step, "entries" => deletion_entries(step) } }
    roots = step == "remove" && root_on_main? ? Generated::TenantRoot.paths(key).map { { "delete" => _1 } } : []
    [ tenants, *roots ]
  end

  # The tenants file for a deletion step: every other tenant as it is, and this one without its interface (drop) or
  # left out (remove).
  def deletion_entries(step)
    others = self.class.file_entries(of: self.class.networked.where.not(id:))
    own = Generated::TenantsFile.for([ self ]).entries.map { _1.merge(interface: nil).stringify_keys }
    step == "drop" ? (others + own).sort_by { Generated::TenantsFile.key_of(_1) } : others
  end

  # Change 2 (ADR 0021 section 5): the tenants file with this tenant's interface set, which adds its Kea subnet, alias
  # and rules. Proposed once: again only when the last one was closed unmerged. Returns the change.
  #
  # Of a tenant with rails of its own, one change for each rail that has an interface and no rules yet. One that comes after
  # others are ready also opens the exposed ports between them, which its approval lists (RailOpenings).
  def propose_assigned!(actor:)
    self.class.transaction do
      lock!
      made = all_rails.select { _1.interface_identifier.present? && !_1.dropping? && (!railed? || !_1.ready?) }
      raise ArgumentError, "#{key}'s interface isn't assigned yet" if made.empty?

      adding = made.reject { |rail| rail.assign_change_request&.then { _1.pending? || _1.applied? } }
      next made.last.assign_change_request if adding.empty?

      adding.filter_map(&:assign_change_request).uniq.each { _1.ended!("Another change took its place.", actor:) unless _1.merged? || _1.merge_unknown? }
      opened = RailOpenings.new(self).for_rails(adding)
      interfaces = adding.map(&:interface_identifier).to_sentence
      one = { "rail" => adding.first.key } if adding.one? && adding.first.change_request_id # added to a tenant that was there
      change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "tenant", title: "Tenant #{name}: rules on #{interfaces}", actor:,
                                      files: [ { "tenants" => { "tenant" => key, "step" => "assign", **one.to_h, "entries" => self.class.file_entries(with: self) } }, *opened ],
                                      audit: { "tenant" => key, "interface" => interfaces })
      adding.each { write_rail!(_1, assign_change_request_id: change.id) }
      update!(assign_change_request: change) if railed?
      change
    end
  end

  # What its root's providers.tf says of its rails, for Generated::TenantRoot: the postures of those it names, and whether the
  # one with the tenant's name is beside them. except: one that goes.
  def root_rails(except: nil)
    left = all_rails.reject { _1.key == except&.key }
    named = left.select(&:long_key?).map(&:posture)
    named.any? ? { rails: named, **(left.any? { !_1.long_key? } ? { first: true } : {}) } : {}
  end

  private

  # Its own columns' rail as a row that counts.
  def own_rails!
    return if railed?

    TenantRail.fill_in!(only: id)
    rails.reset
    rails.sole.update!(attributes.slice(*TenantRail::PROGRESS))
    update!(railed: true)
  end

  # Its own columns after its rails: one's network (the one with its name, which files that name no rail mean, or the first),
  # and as ready as the readiest, so one that is stuck stops nothing.
  def mirror_rails!
    states = all_rails.map(&:state)
    now = %w[ready awaiting_assignment creating deleting].find { states.include?(_1) }
    update!(**(bare_rail || rail).attributes.slice(*(NETWORK_COLUMNS - [ "state" ])).symbolize_keys, state: now, note: all_rails.filter_map { _1.note.presence unless _1.dropping? && now == "ready" }.first)
  end

  def propose_deletion!(actor:, step:, title:)
    change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "tenant", title:, actor:, files: deletion_files(step), audit: { "tenant" => key, "step" => step })
    update!(delete_change_request: change)
    change
  end

  # Nothing of it left on main: its changes' pull requests still open on GitHub are closed, and the row goes.
  def clear!(actor:)
    [ change_request, assign_change_request, delete_change_request, root_change_request ].compact.uniq.each { _1.failed? && _1.plan_again? ? _1.ended!("Tenant #{name} is deleted.", actor:) : _1.close_pull!(actor:) }
    Audit.record(actor:, action: Audit::Actions::TENANT_DELETED, target: self, changes: { "vlan" => all_rails.map(&:vlan_id).then { _1.one? ? _1.first : _1.to_sentence }, "subnet" => all_rails.map(&:cidr).to_sentence })
    destroy!
    :cleared
  end

  # A legacy tenant has no network, and a new one has it all and a name that isn't reserved; its key, root and state
  # prefix follow from its name either way (the database checks the same).
  def shaped_by_its_kind
    return if name.blank?

    errors.add(:key, "must be #{Tenants::Roots.key_for(name, legacy:)}") unless key == Tenants::Roots.key_for(name, legacy:)
    expected = Tenants::Roots.key_for(name, legacy:)
    errors.add(:root, "must be #{Tenants::Roots.path(expected)}") unless root == Tenants::Roots.path(expected)
    errors.add(:state_prefix, "must be #{Tenants::Roots.state_prefix(expected)}") unless state_prefix == Tenants::Roots.state_prefix(expected)
    if legacy?
      errors.add(:railed, "isn't a legacy tenant's") if railed?
      NETWORK_COLUMNS.each { errors.add(_1, "isn't a legacy tenant's: legacy tenants are never converted") unless self[_1].nil? }
    else
      errors.add(:name, "is reserved") if self.class.reserved?(name)
      errors.add(:posture, "must be one of #{Tenants::POSTURES.join(', ')}") unless Tenants::POSTURES.include?(posture)
      errors.add(:state, "must be one of #{STATES.join(', ')}") unless STATES.include?(state)
      errors.add(:vlan_id, "can't be blank") if vlan_id.nil?
      errors.add(:subnet, "can't be blank") if subnet.nil?
    end
  end
end
