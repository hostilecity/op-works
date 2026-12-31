# A change the console makes through a pull request (P2-APPROVE-APPLY, FR-S.2, ADR 0001; mockup run.html, "Plan and
# approval"). Request a VM, Resize and Retire (P2-REQUEST, P2-RESIZE) create one with the generated files to write or
# delete. Then:
#
#   proposing             a propose run writes the files on a branch, opens the pull request and plans its head
#   waiting_for_approval  an operator approves the plan with a second factor, or rejects it
#   applying              an apply run merges the pull request if its checks passed, plans the merged commit on main,
#                         and applies only if the plan is the one approved (Runs::MainMoved); otherwise the new plan
#                         waits for a new approval
#   applied, rejected, failed
#
# root: the Terraform root it plans first (Tenants::Roots): a tenant's key, or network for an access or tenant change.
# files: one generated file, [{ "write" => { InstanceFile's values } }] or [{ "delete" => "<root>/instance_<n>.tf" }],
# as its kind says (review R91-7): a request writes a VM from an image, a resize writes, a retire deletes. (The
# agent_version kind wrote [{ "agent_version" => "0.2.0" }], the fleet agent version file; since 2026-12-17 (owner: the
# release is chosen at install) it is a legacy kind: its rows are kept, read-only, and no new one is made.) A services change writes [{ "services" => { "name" => ..., "services" => { role => inputs } } }], the instance's services
# file (P4-INSTALL), checked against the catalog the worker last recorded from main; Ansible checks and applies it.
# A services change of Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE) also writes [{ "tunnel" => { TunnelFile's values } }]
# second, the instance's tunnel file, or deletes it ({ "delete" => its path }) when it removes the tunnel: its check is
# Terraform's plan and Ansible's, and its apply runs Terraform, then Ansible (Runs::TunnelWork).
# A tenant change writes [{ "tenants" => { "tenant" => ..., "step" => "create" or "assign", "entries" => [...] } }], the
# generated tenants file (ACCESS-SEGMENTS, ADR 0021 section 5): step create plans and applies the host root and then the
# network project, under one approval of both plans; step assign, the network project alone. Since TENANT-CREATE, step
# create also writes the tenant's own root, its four files after the tenants file
# ({ "tenant_root" => { "tenant" =>, "file" => "backend.tf", "bucket" => } }, Generated::TenantRoot), and plans and
# applies that root first, which must show no changes. Step root writes those four files alone, for a tenant made before
# TENANT-CREATE (Write its root), and plans that root alone; step remove deletes them ({ "delete" => path }) after the
# tenants file, when its root is on main. A move takes a VM into another tenant's root across Terraform states
# (TENANT-MOVE, ADR 0023 point 5; MoveChange): root is the target's, source_root the root it leaves; tidy deletes a
# move's import and removed files once it's done, and revert puts a move's files back after a failed step 1.
# A tenant_root change deletes an emptied legacy tenant's whole root folder (LEGACY-TENANT-DELETE, ADR 0023 point 3;
# LegacyTenantDeletion): its one file entry is [{ "tenant_root" => { "tenant" => "legacy/<name>", "step" => "delete" } }],
# its root that tenant's, its target_path the folder; its plan is the root's on the commit's parent, which must show no
# changes, and on merge it has nothing to apply.
# Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, ADR 0025): an access_control change writes or deletes instances'
# access_control_<vm>.tf ([{ "access_control" => { "tenant", "name", "hostnames" } }] or [{ "delete" => path }]), with
# the root's variables.tf as well when it is the first or the last there ({ "tenant_root" => { ..., "access" => } }), and
# the list it empties when the last address of a list is removed ({ "access_list" => { "name", "addresses" => [] } });
# its roots are its files' tenants'. An access_list change saves a list's addresses with no file and no pull request
# ([{ "access_list" => { "name", "addresses", "roots" } }]): its plans are of main as it is, with the new addresses
# passed in, and its apply plans main again and applies those plans (of_main?). A put_back change (APPLY-MAIN, PutBackRequest)
# has no file and no pull request either ([{ "put_back" => { "name" => the instance it was asked for on, or nil } }]): it plans
# its whole root from main as it is, so what was changed outside the console, and what main has that was never applied,
# becomes as main says. For several tenants under one approval (PutBackSeveralRequest) it holds "tenants" (their keys),
# "left_out" (key => why it couldn't be planned) and "done" (put back before the change stopped) as well.
# target_path
# is that file's path: an instance has at most one pending change, which the database enforces
# (review R91-1).
class ChangeRequest < ApplicationRecord
  include MoveChange
  include RenameChange
  include RailMoveChange
  include TenantChange
  include DetachChange
  include ChangeReach
  include ChangeOnline

  # A change refused because a move holds one of its roots (TENANT-MOVE): RequestLock.hold says why on the form.
  class Held < StandardError; end

  # superseded: a tenant change merged but stuck (failed after its merge), replaced by its tenant's deletion, which
  # writes the tenants file again (ACCESS-SEGMENTS part 5). Its file stays on main; it's no longer pending. Since
  # CHANGE-PR-CLEANUP also a change that failed unmerged and was replaced by a later change of the same file
  # (superseded_by): nothing of it is on main, and its pull request is closed.
  STATES = %w[proposing waiting_for_approval applying applied rejected failed superseded].freeze
  OPEN = %w[proposing waiting_for_approval applying].freeze

  belongs_to :plan_run, class_name: "Run", optional: true
  belongs_to :apply_run, class_name: "Run", optional: true
  has_many :steps, -> { order(:id) }, class_name: "ChangeStep", inverse_of: :change_request, dependent: nil # CHANGE-STEPS: Runs::StepRecorder writes them
  # The latest Fleet Security run for this change (ADR 0015): a retire's host retirement, or the fleet agent's Remove's
  # (FLEET-AGENT-SERVICE); a request's pre-registration before then.
  belongs_to :fleet_run, class_name: "Run", optional: true
  # The later change of the same file that took this one's place (CHANGE-PR-CLEANUP).
  belongs_to :superseded_by, class_name: "ChangeRequest", optional: true

  KINDS = %w[request resize retire services access access_migrate tenant move tidy revert tenant_root access_control access_list volume_add volume_attach volume_grow volume_delete rebuild rename volume_detach put_back rail_move deploy_key ssh_key].freeze
  # An ssh_key change (SSH-KEYS) adds a key to the ones on every instance ([{ "personal_keys" => { "add", "roots", "lines" } }]), or takes
  # one off them ("remove" => { "fingerprint", "name" }), and then writes the list of removed ones ({ "removed_keys" => { "keys" } }). Its
  # plans are every instance root's, as each takes the list; its own root, for the pull request's place in the queue, is the network.
  # A deploy_key change (DEPLOY-KEY-INSTANCE) adds the deploy key of an instance that is there ([InstanceKey.file]): Terraform has nothing
  # to do for it, and Runs::SshKeysJob puts it on the instance after the merge. One from before a key was one instance's has no name
  # in it: it is its tenant's, which it goes on as it was approved (gives_tenant_key?).
  # A rename (INSTANCE-RENAME) writes an instance's files under its new name and every other file that names it; RenameChange
  # has its files, its steps and the names.
  # A rebuild (VOLUME-REBUILD, ADR 0017) writes the instance's file again with the current image and its rebuild marker
  # set to the change's own id ([{ "write" => ... }]): the plan replaces its VM, and only it, keeping every volume.
  # Volumes (VOLUME-DISKS, ADR 0017): an Add writes the instance's file with a new volume; an Attach writes it with an
  # unattached volume, then the volumes file it leaves, written without it or deleted with its last
  # ([{ "write" => ... }, { "volumes" => { "name" => <retired instance>, "volumes" => [...] } }]). A retire of an instance
  # with volumes writes its volumes file last, with the volumes it already holds. Each is applied by Terraform, then
  # the volumes Ansible step formats and mounts an added or attached one (Runs::VolumesJob).
  VOLUME_KINDS = %w[volume_add volume_attach].freeze
  # A Grow or a Delete of one volume (volume_path, its disk file): an attached one's instance file, written with the
  # volume grown or without it ([{ "write" => ... }]); an unattached one's volumes file, the same way
  # ([{ "volumes" => { "name", "volumes" } }], deleted with its last). A Delete's file has no block for the volume, so
  # no prevent_destroy for it either: the plan check allows that one deletion and nothing else. An attached volume's
  # Grow powers its instance off and on again around the apply, and a Delete unmounts it first (Runs::VolumeSequence).
  VOLUME_CHANGE_KINDS = %w[volume_grow volume_delete].freeze
  # Every kind about one volume: those, and its Detach (DetachChange).
  VOLUME_PATH_KINDS = [ *VOLUME_CHANGE_KINDS, "volume_detach" ].freeze
  # Kinds kept only for the history of their rows (LEGACY_KINDS): read-only, never made again, never planned or applied.
  # agent_version: Settings, Fleet agent's changes of the version file, gone with it (owner, 2026-12-17).
  LEGACY_KINDS = %w[agent_version].freeze
  # The kinds that change the network project's file, never a tenant's root.
  NETWORK_KINDS = %w[access access_migrate tenant].freeze
  # The kinds a later change of the same file supersedes when they failed unmerged (CHANGE-PR-CLEANUP): one instance's
  # file, which nothing else follows. A tenant's changes are its tenant's to end (Tenant.release!,
  # TenantDeletion), and a move's are its own (Resume, Revert, Abandon); a tenant_root change holds a whole folder.
  SUPERSEDABLE_KINDS = %w[rail_move request resize retire services access access_migrate access_control volume_add volume_attach volume_grow volume_delete rebuild rename volume_detach put_back deploy_key ssh_key].freeze
  TENANT_STEPS = %w[create assign drop remove root].freeze
  # The job types each kind proposes and applies with: Terraform's, or Ansible's for a change of services (P4-INSTALL).
  PROPOSE_JOB = Hash.new("propose").merge("services" => "service_propose").freeze
  APPLY_JOB = Hash.new("apply").merge("services" => "service_apply").freeze
  # Where the change's Fleet Security host stands (ADR 0015). An applied retire, or an applied services change that removed
  # the fleet agent (FLEET-AGENT-SERVICE): retiring, then retired, absent (no such host), by_hand (not the console's to
  # retire) or retire_failed. nil: Fleet Security has no part in it. registering, registered and register_failed are a
  # request's from before FLEET-AGENT-SERVICE, kept for its history.
  FLEET_STATES = %w[registering registered register_failed retiring retired absent by_hand unchecked retire_failed].freeze
  # fleet_host_id: on a retire, the instance's host (Instance#fleet_host_id), copied when the retire opens, so the retire
  # acts on that host and no other (review R107-B1); on the agent's Remove, copied when its apply has uninstalled it. On a
  # request from before FLEET-AGENT-SERVICE, the host Fleet Security pre-registered for it.

  validates :state, inclusion: { in: STATES }
  validates :kind, inclusion: { in: KINDS + LEGACY_KINDS }
  validates :kind, exclusion: { in: LEGACY_KINDS, message: "%{value} is kept for history only: no new one is made" }, on: :create
  validates :fleet_state, inclusion: { in: FLEET_STATES }, allow_nil: true
  # An access or tenant change is the network project's (ADR 0016, ADR 0021); every other kind is a tenant root's.
  # Checked when the change is made, or its root changes: a change keeps its root once that root's legacy tenant is deleted
  # (LEGACY-TENANT-DELETE), so its later updates (a retire's Fleet Security step, a pull request closed) still save.
  validates :root, inclusion: { in: ->(change) { change.roots_allowed } }, if: :roots_checked?
  validates :source_root, inclusion: { in: ->(change) { Tenants::Roots.vm - [ change.root ] } }, allow_nil: true, if: :roots_checked?
  validates :title, presence: true, length: { maximum: 120 }
  validates :volume_path, format: { with: Generated::InstanceFile::VOLUME_PATH }, if: -> { VOLUME_PATH_KINDS.include?(kind) }
  validates :volume_path, absence: true, unless: -> { VOLUME_PATH_KINDS.include?(kind) }
  validate :files_are_generated_files, unless: :legacy?
  validate :files_match_kind, unless: :legacy?
  validate :exposure_in_files, if: :exposure
  validate :image_not_retired

  before_validation :render_services_files, on: :create
  before_validation :set_target_path, unless: :legacy?

  # A tenant being deleted takes one kind: an unattached volume's Delete (Tenants::Roots.deleting).
  def roots_allowed
    return [ Tenants::Roots::NETWORK ] if (NETWORK_KINDS + %w[ssh_key]).include?(kind)

    kind == "volume_delete" ? Tenants::Roots.vm + Tenants::Roots.deleting : Tenants::Roots.vm
  end

  scope :waiting, -> { where(state: "waiting_for_approval") }
  # Not finished with its file: open, or merged and not applied yet (Plan again), whose file is already on main.
  scope :pending, -> { where(state: OPEN).or(where(state: "failed").where.not(merge_sha: nil)) }
  # Holds its name: pending. No other change may take the name.
  scope :holding, -> { pending }
  # Changes that reached main, newest first: what main's file says is the first one's (review R91-3).
  scope :merged_newest_first, -> { where.not(merged_at: nil).order(merged_at: :desc, id: :desc) }

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  # The deploy key that the instance it makes was to get ("type body"), for the plan's summary; nil without one.
  attr_accessor :planned_deploy_key

  def merged? = merge_sha.present?

  # The instances that were there which its approval gives a deploy key, as its page named them.
  def puts_key_on = Array(plan_facts&.fetch("puts_key_on", nil))

  # The deploy key it gives its instance (InstanceKey), as its file has it, or nil. A rename or a move only takes one along.
  def instance_key = (key_files.first&.fetch("deploy_key", nil)&.then { _1 if _1["name"] } if %w[request rebuild deploy_key].include?(kind) && files_shaped?)

  # The fingerprint of the key whose place that one takes, or nil.
  def replaces_key = instance_key&.fetch("replaces", nil)

  # With those that one took the place of by hand, which its instance may still have.
  def replaced_keys
    return [] unless replaces_key

    has = Instance.current.find_by(tenant: root, name: instance_name)
    has&.deploy_key&.fetch("fingerprint") == replaces_key ? InstanceKey.going(has) : [ replaces_key ]
  end

  # Whether it takes its instance's deploy key off main (InstanceKey.remove!): its file deleted, where main has one, and its fingerprint
  # with those that were taken off.
  def removes_key? = kind == "deploy_key" && files_shaped? && files.none? { _1.key?("deploy_key") }

  # Whether it takes a key off every instance (SshKey#remove!), and that key's fingerprint, or nil.
  def removes_common_key? = removes_common.present?

  # Whether it rotates the console's own key, or takes one of a rotation's two keys off main (ConsoleKeyRotation).
  def rotates_consoles_key? = kind == "ssh_key" && files_shaped? && files.first["personal_keys"]&.dig("add", "console") == true

  def removes_consoles_key? = kind == "ssh_key" && files_shaped? && files.first["personal_keys"]&.dig("remove", "console") == true

  # The fingerprint of the key that the one it adds to every instance takes the place of (Rotate), or nil.
  def rotates_key = (files.first["personal_keys"]&.dig("add", "rotates") if kind == "ssh_key" && files_shaped?)

  def removes_common = (files.first["personal_keys"]&.dig("remove", "fingerprint") if kind == "ssh_key" && files_shaped?)

  after_update(if: -> { saved_change_to_state?(to: "rejected") && removes_common_key? }) { merged? ? SshKey.removed!(self) : SshKey.kept!(self) }

  after_update(if: -> { saved_change_to_state?(to: "rejected") && (rotates_consoles_key? || removes_consoles_key?) }) { ConsoleKeyRotation.settle!(self) }

  # The fingerprint of the key it takes off, once its run read main, or nil.
  def removes = (old_keys&.last if removes_key?)

  after_update(if: -> { saved_change_to_state?(to: "rejected") && removes_key? }) { InstanceKey.kept!(self) }

  # The fingerprints of the deploy keys that are taken off its instance, as it writes them, or nil when it doesn't.
  def old_keys = files.find { _1.key?("old_keys") }&.then { _1["old_keys"]["keys"].pluck("fingerprint") }

  # Whether its instance was to get its tenant's deploy key, from before a key was one instance's: it asked for it, or its approval says
  # so. It still does, so what was approved is what is applied.
  def gives_tenant_key?
    return false unless %w[request rebuild deploy_key].include?(kind) && files_shaped? && instance_key.nil? && !removes_key?

    key_files.any? || Array(ssh_keys).any? { _1["kind"] == "deploy" && _1["name"] != Runs::InstanceKeys::OWN }
  end

  # Records the merge: main's file is this change's from now on (review R91-3).
  def merged!(sha) = update!(merge_sha: sha, merged_at: merged_at || Time.current)


  def open? = OPEN.include?(state)

  # A row of a legacy kind (LEGACY_KINDS), kept read-only for its history.
  def legacy? = LEGACY_KINDS.include?(kind)

  # The release a legacy agent_version change set, from its files, for its page; nil for any other kind.
  def legacy_agent_version = kind == "agent_version" && files_shaped? ? files.first["agent_version"].to_s.presence : nil

  def audit_label = "Change ##{id}: #{title}"

  # The generated files, as the writer takes them: [[:write, InstanceFile] or [:delete, path]].
  def file_operations = own_operations + unmoved_files.map { [ :write, Generated::Moved::Dropped.new(path: _1.fetch("path"), content: _1.fetch("content")) ] }

  # Those of files alone, without the files written again only to leave out a done rename's block (unmoved_files).
  def own_operations
    return [] if legacy? # its file is gone; its path stays in target_path
    return [ [ :delete_root, Tenants::Roots.path(root) ] ] if kind == "tenant_root" # the whole folder (LEGACY-TENANT-DELETE)

    files.reject { _1.key?("access_list") || _1.key?("put_back") }.map do |file|
      if file.key?("write")
        [ :write, Generated::InstanceFile.new(**file.fetch("write").symbolize_keys.merge(tenant: file["tenant"] || root, **moved_from(file))) ]
      elsif file.key?("import")
        values = file.fetch("import")
        [ :write, Generated::MoveFiles::ImportFile.new(tenant: root, name: values.fetch("name"), record_id: values["record_id"]) ]
      elsif file.key?("removed")
        [ :write, Generated::MoveFiles::RemovedFile.new(tenant: source_root, name: file.fetch("removed").fetch("name")) ]
      elsif file.key?("tenants")
        [ :write, Generated::TenantsFile.new(entries: file.fetch("tenants").fetch("entries").map { _1.symbolize_keys }) ]
      elsif file.key?("deploy_key")
        values = file.fetch("deploy_key")
        [ :write, (values["name"] ? Generated::InstanceKeyFile : Generated::DeployKeyFile).new(**values.slice("tenant", "name", "public_key", "replaces").symbolize_keys) ]
      elsif file.key?("old_keys")
        [ :write, Generated::OldKeysFile.new(**file.fetch("old_keys").slice("tenant", "name", "keys").symbolize_keys) ]
      elsif file.key?("personal_keys")
        [ :write, Generated::PersonalKeysFile.new(lines: file.fetch("personal_keys").fetch("lines")) ]
      elsif file.key?("removed_keys")
        [ :write, Generated::RemovedKeysFile.new(keys: file.fetch("removed_keys").fetch("keys")) ]
      elsif file.key?("tenant_root")
        [ :write, Generated::TenantRoot::File.new(**file.fetch("tenant_root").slice("tenant", "file", "bucket", "access", "rails", "first").symbolize_keys) ]
      elsif file.key?("access_control")
        values = file.fetch("access_control")
        [ :write, Generated::AccessControlFile.new(tenant: values.fetch("tenant"), name: values.fetch("name"), hostnames: values.fetch("hostnames"), **moved_from(file)) ]
      elsif file.key?("access")
        values = file.fetch("access")
        [ :write, Generated::AccessFile.new(name: values.fetch("name"), state: values.fetch("state")) ]
      elsif file.key?("tenant_access")
        values = file.fetch("tenant_access")
        [ :write, Generated::TenantAccessFile.new(tenant: values.fetch("tenant"), state: values.fetch("state")) ]
      elsif file.key?("tunnel")
        values = file.fetch("tunnel")
        [ :write, Generated::TunnelFile.new(tenant: root, **values.slice("name", "tunnel_name", "account_id", "dns_zone", "routes").symbolize_keys, **moved_from(file), zones: values["zones"].to_h,
                                             takeovers: values["takeovers"].to_h.transform_values { _1["record"] }, let_go: values["leaving"].to_h.select { |_, record| record["kept"] }.keys) ]
      elsif file.key?("volumes")
        values = file.fetch("volumes")
        volumes = Array(values.fetch("volumes"))
        volumes.empty? ? [ :delete, Generated::VolumesFile.path_for(root, values.fetch("name")) ] : [ :write, Generated::VolumesFile.new(tenant: root, name: values.fetch("name"), volumes:) ]
      elsif file.key?("services")
        values = file.fetch("services")
        if values["content"].is_a?(String) || MOVE_KINDS.include?(kind) || kind == "rename"
          [ :write, Generated::ServicesFile::Rendered.new(tenant: values["tenant"] || root, name: values.fetch("name"), content: values["content"]) ]
        else
          [ :write, Generated::ServicesFile.new(tenant: root, name: values.fetch("name"), services: values.fetch("services"), catalog: services_catalog) ]
        end
      else
        [ :delete, file.fetch("delete") ]
      end
    end
  end

  # The name a rename's file moves from (INSTANCE-RENAME), or nothing for any other file.
  def moved_from(file) = file["moved_from"] ? { moved_from: file["moved_from"] } : {}

  # The path of each file it writes or deletes, from what it recorded alone: for its page. Nothing is generated again as
  # for paths, so it opens after its tenant is deleted, or once the catalog no longer has a service it wrote.
  def recorded_paths = legacy? ? [ target_path ].compact : files.reject { _1.key?("access_list") || _1.key?("put_back") }.map { recorded_path(_1) }

  def paths = legacy? ? [ target_path ].compact : file_operations.map { |operation, target| operation == :write ? target.path : target }

  # Why no instance can be made now, or nil: its first boot would get a key that main lists and nobody added here (SSH-KEYS).
  def stranger_refusal
    return unless %w[request rebuild].include?(kind) && !merged?

    SshKey.staying.find_by(stranger: true)&.then { "Main lists the SSH key #{_1.name}, which nobody added here, and a new instance would get it. Look at it in Settings, SSH keys." }
  end

  # Why a request can't be approved for its operating system, or nil (UBI-REQUEST): it was switched off, or its support
  # ended, since it was requested. Its image is kept until then (Image.paths_in_use).
  def system_refusal
    ImageFamilies[Image.family_of(files.first.dig("write", "image_ovf"))]&.closed if kind == "request" && waiting_for_approval?
  end

  # Why a legacy tenant's deletion can't be approved or merged now (LEGACY-TENANT-DELETE), or nil: its refusals again,
  # with this change left out of what's pending on its root. nil for any other kind.
  def root_deletion_refusal
    return nil unless kind == "tenant_root"

    tenant = Tenant.find_by(key: root) or return "Tenant #{Tenants::Roots.label(root)} is gone."
    LegacyTenantDeletion.new(tenant:, change: self).refusal
  end

  # The Terraform roots the change plans and applies, in order (ADR 0021 section 5): a tenant's first change is the host
  # root's port group and then the network project's VLAN device; every other change is its own root's alone.
  #
  # A tenant's removal (step remove) runs the other way: the network project first, its VLAN device, then the host root,
  # its port group, so nothing on OPNsense is left using a VLAN ESXi no longer carries. Its root's files go in the same
  # commit, with nothing to plan: the worker checked its state is empty first (Runs::ProposeJob).
  #
  # Since TENANT-CREATE (ADR 0023 point 3), a first change that writes the tenant's root plans and applies it first: its
  # plan must show no changes, and its apply writes the root's first, empty state. It's the apply most likely to fail on a
  # first run (the state account's access to tenants/), and first, a failure there leaves nothing made in ESXi or
  # OPNsense. The order is safe: the root reads nothing the host root or the network project makes, since its
  # tenant_port_group is null until change 2 sets the tenant's interface, so its placement looks up no port group yet.
  # Write its root (step root) is that root alone.
  #
  # A move plans its target, then its source, then the network project (TENANT-MOVE); its revert the same three, and
  # its tidy change the target and the source.
  def roots
    return [ root, source_root, Tenants::Roots::NETWORK ] if %w[move revert].include?(kind)
    return rename_roots if kind == "rename"
    return [ Tenants::Roots::NETWORK, root ] if moves_rail?
    return files.first.fetch("access_list").fetch("roots") if kind == "access_list"
    return put_back_roots if puts_back_several?
    return files.first.fetch("personal_keys").fetch("roots") if kind == "ssh_key"
    return [ root, *AccessControl.entries(self).map { AccessControl.owner(_1.first).first } ].uniq if kind == "access_control"
    return [ online.to_h["tenant"], root ].compact.uniq if signs_in? # an app's sign-in, before its hostname (ChangeOnline)
    return [ root, source_root ] if kind == "tidy"
    return [ root ] unless kind == "tenant"

    case tenant_step
    when "create" then [ *(tenant_key if writes_root?), Tenants::Roots::HOST, Tenants::Roots::NETWORK ]
    when "remove" then [ *(tenant_key if writes_root?), Tenants::Roots::NETWORK, Tenants::Roots::HOST ] # its root first: it lets go of the port group
    when "root" then [ tenant_key ]
    else [ root ]
    end
  end

  # A tenant change's tenant (its key), and its step: create (change 1) or assign (change 2, the interface set); when
  # deleting, drop (its interface taken out: its rules, Kea subnet and alias go) or remove (the tenant taken out: its
  # VLAN device and port group go); root, its root's files alone (Write its root).
  def tenant_key = kind == "tenant" ? (files.first["tenants"] || files.first["tenant_root"])&.fetch("tenant", nil) : nil

  # The one rail it adds to a tenant that was there or drops from it, by its key, or nil (RailAddition, RailDrop).
  def tenant_rail = kind == "tenant" ? files.first.dig("tenants", "rail") : nil

  # The rail that the instance it writes is on, by posture, or nil.
  def rail = files_shaped? ? files.first.dig("write", "rail") : nil

  # What a rail's drop takes out of the network project beside the rail itself, by address (RailDrop#rules_gone).
  def rules_dropped = tenant_rail ? Array(files.first.dig("tenants", "gone")) : []

  # The openings between a tenant's rails that it lists, by their ids: of a port it exposes, or of a rail that becomes ready.
  def opens = moves_rail? ? opening_rules.filter_map { _1["id"] if _1["opening"] } : exposure ? (exposure["operation"] == "expose" ? exposure["opens"].map { _1["id"] } : []) : (tenant_step == "assign" ? Array(tenant_access_for(tenant_key).to_h["openings"]).map { _1["id"] } : [])

  # The rules a port it exposes or closes has, as Runs::ReachWork compares them, and the file's state with them.
  def exposure_rules = exposure["opens"].map { |opening| { "id" => opening["id"], "opening" => true, "tenant" => TenantRail.tenant_of(opening["from"]), "from" => opening["from"], "to" => exposure["vm"], "vm" => exposure["vm"], "port" => exposure["name"], **exposure.slice("ports", "protocol") } }

  # A port to close whose opening main's file hasn't any more, as it was changed back on GitHub: there is nothing to merge, and the firewall
  # still has it. It counts as merged where main was then (Runs::ProposeJob#closed_already!), and can only be finished.
  def closed_on_main? = merged? && pr_number.nil? && exposure.to_h["operation"] == "remove"

  def exposure_state = tenant_access_entries.values.first.to_h

  def tenant_step = kind == "tenant" ? (files.first.key?("tenant_root") ? "root" : files.first.dig("tenants", "step")) : nil

  # Whether the change writes its tenant's own root (TENANT-CREATE): change 1 since then, or Write its root.
  def writes_root? = kind == "tenant" && files.any? { _1.key?("tenant_root") }

  def pending? = OPEN.include?(state) || (failed? && merged?)

  # The instance this change is for, by its file's name: also the VM's hostname.
  # A put_back's is the one it was asked for on, or "" for its whole tenant.
  # A tenant's deploy key, from before a key was one instance's, is its whole tenant's.
  def instance_name = kind == "ssh_key" || (kind == "deploy_key" && gives_tenant_key?) ? "" : puts_back? ? files.first["put_back"]["name"].to_s : File.basename(target_path.to_s).sub(/(?:\.services\.yml|\.deploy\.(?:pub|old)|\.tf)\z/, "").sub(/\A(?:instance|access_control|access|import|removed)_/, "")

  # Whether the volume a Grow or Delete acts on is attached: its instance's file is the change's.
  def attached_volume? = VOLUME_CHANGE_KINDS.include?(kind) && files.first.to_h.key?("write")

  # Why a volume's Delete can't be approved, or nil: a service whose input on main, as the worker last recorded it, or in
  # an open services change of the instance, is on the volume (Volume.use_refusal; owner, 2026-12-19). Checked when it
  # is opened and here; the apply checks main's file again just before the unmount (Runs::VolumeSequence). Else, that it
  # is attached at all (attached_delete). A Detach's the same, which leaves the service without its data.
  def volume_in_use
    if detach?
      refusal = Volume.move_refusal(root, instance_name, done: "detached") || Volume.use_refusal(Volume.instance_services(root, instance_name), "/srv/#{volume_name}", done: "detached") || Volume.kept_refusal(root, instance_name, volume_name, done: "detached")
      return refusal && "#{refusal}.#{' Reject this change.' unless merged?}"
    end
    return nil unless kind == "volume_delete" && attached_volume?

    mount = "/srv/#{File.basename(volume_path, '.vmdk')}"
    refusal = Volume.move_refusal(root, instance_name) || Volume.use_refusal(Volume.instance_services(root, instance_name), mount) || attached_delete
    "#{refusal}. #{put_back_words || 'Reject this change.'}" if refusal
  end

  # Why a Delete of an attached volume can't work yet, or nil for any other change: Terraform would delete its file before
  # it takes it off the instance (VOLUME-DELETE-ATTACHED). None is opened now; one opened before that was refused may be.
  def attached_delete
    Volume.attached_words(File.basename(volume_path, ".vmdk"), instance_name) if kind == "volume_delete" && attached_volume?
  end

  # What to do once such a Delete is merged: main no longer declares the volume, and nothing can be applied. Reverting its
  # pull request puts the file back as the console wrote it; an edit by hand would break its checksum (Generated::Header).
  def put_back_words
    return nil unless merged? && attached_delete

    "Main no longer declares volume #{File.basename(volume_path, '.vmdk')}: revert pull request ##{pr_number} on GitHub#{', then refresh and reject this change' if untouched?}."
  end

  # What to do about a merged Add or request whose new volume can't be made (Runs::VolumeFolders), as for such a Delete.
  def undo_add_words = ("Revert pull request ##{pr_number} on GitHub, then refresh, reject this change and ask for it again." if merged? && adds_volume?)

  def adds_volume? = kind == "volume_add" || (kind == "request" && Array(files.first.to_h.dig("write", "volumes")).any?)

  # The volumes an Add or a request makes, as its instance's file declares them: an Add's comes last (VolumeRequest), and a
  # request's are all but those it takes from a volumes file (attaches).
  def new_volumes
    return [] unless adds_volume?

    volumes = files.first["write"]["volumes"]
    attached = files.flat_map { Array(_1.dig("volumes", "attaches")) }
    kind == "request" ? volumes.reject { attached.include?(_1["path"]) } : volumes.last(1)
  end

  # Whether such an Add or request was reverted, so that it may be rejected though it was merged: a plan started since the
  # merge found neither its new volumes nor, for a request, its instance, on main or in state.
  def undone_add?
    return false unless failed? && merged_at && adds_volume?
    return false unless Run.exists?([ "job_type = 'plan' AND root = ? AND state = 'succeeded' AND started_at > ?", root, merged_at ])

    !Volume.current.exists?(tenant: root, path: new_volumes.map { _1["path"] }) && !(kind == "request" && Instance.current.exists?(tenant: root, name: instance_name))
  end

  # Whether such a Delete was undone whole, so that the change may be rejected though it was merged: nothing was touched
  # by it, and a plan started since the merge saw the volume on its instance on main again and its file in state.
  def put_back?
    return true if undone_add?
    return false unless failed? && merged_at && put_back_words && untouched?

    Volume.current.joins(:last_plan_run).where(tenant: root, path: volume_path, instance_name:).where.not(recorded_gb: nil).exists?([ "runs.started_at > ?", merged_at ])
  end

  # Why a rebuild can't be approved, or nil (VOLUME-REBUILD; owner, 2026-12-21): a service whose data is on the system
  # disk now that the operator didn't confirm losing when the change opened (rebuild_data_lost), or one whose data can't
  # be told while no plan has recorded the catalog. Checked when it opens (RebuildRequest) and here.
  def rebuild_unconfirmed
    return nil unless kind == "rebuild"

    instance = Instance.current.find_by(tenant: root, name: instance_name) or return "#{instance_name} isn't an instance now. Reject this change."
    other = rebuild_system_refusal and return other

    lost = RebuildRequest.new(instance:).data_on_system_disk
    return "#{instance_name}'s services can't be checked until a plan records the catalog from main: Refresh on Instances, then approve." if lost.nil? && ServicesRequest.new(instance:).current.any?

    unconfirmed = Array(lost) - Array(rebuild_data_lost)
    return nil if unconfirmed.empty?

    "#{unconfirmed.to_sentence} #{unconfirmed.one? ? 'is' : 'are'} on the system disk now, which this rebuild's confirmation didn't cover. Reject this change, then rebuild again."
  end

  # Why a rebuild that isn't merged can't go on, or nil (UBI-REQUEST): its image is another system's than the instance is
  # said to run, so it would replace that system. Checked when it opens (RebuildRequest), at approval, with
  # rebuild_unconfirmed, and before the merge (Runs::ApplyJob): it may have been said since, of a failed one planned again.
  def rebuild_system_refusal
    return unless kind == "rebuild" && !merged? && (instance = Instance.current.find_by(tenant: root, name: instance_name))&.family

    found = Image.family_of(files.first.dig("write", "image_ovf")) || RebuildRequest.new(instance:).family
    return if found.nil? || found == instance.family

    said, new = [ instance.family, found ].map { ImageFamilies[_1]&.label || _1 }
    "#{instance_name} is said to run #{said}, and this rebuild would put #{new} on it. Reject this change."
  end

  # The operator says the instance the worker powered off for this change's Grow, and didn't power on again, is on or
  # off as they want it: the change's runs stop powering it on (Runs::VolumeSize#restore_power!). False when there is
  # nothing to confirm.
  def power_checked!(actor:)
    self.class.transaction do
      lock!
      next false unless volume_powered_off_at

      off_at = volume_powered_off_at
      update_columns(volume_powered_off_at: nil, updated_at: Time.current)
      Audit.record(actor:, action: Audit::Actions::CHANGE_POWER_CHECKED, target: self, changes: { "powered_off_at" => off_at.utc.iso8601, "instance" => instance_name })
      true
    end
  end

  # A failure's message, saying so when the worker powered the change's instance off for a Grow and didn't power it on
  # again (Runs::VolumeSequence), unless it says so already.
  def with_power_note(message)
    return message unless volume_powered_off_at
    return message if message.to_s.match?(/may (?:still )?(?:be )?power(?:ed)? off|is powered off|powered \S+ off for this (?:grow|rebuild)/)

    "#{message.to_s.delete_suffix('.')}. #{instance_name} may be powered off: the worker powered it off for this #{power_purpose}. Plan again powers it on first, or power it on in ESXi's host client " \
      "and confirm on this change's page."
  end

  # What the worker powers the instance off for: a Grow's, or a rebuild's (VOLUME-REBUILD) clean shutdown.
  def power_purpose = kind == "rebuild" ? "rebuild" : "grow"

  # A system disk's Grow, which is a resize to look at, by its title (ResizeRequest).
  def grows_system_disk? = kind == "resize" && title.to_s.start_with?("#{ResizeRequest::GROW_TITLE} ")

  # The size a Grow asks for.
  def grown_to = Array(files.first.dig("write", "volumes") || files.first.dig("volumes", "volumes")).find { _1["path"] == volume_path }&.fetch("size_gb")

  # The services file a request writes beside its VM (SERVICES-MARKETPLACE), or nil.
  def services_file = kind == "request" ? files.find { _1.is_a?(Hash) && _1.key?("services") }&.fetch("services") : nil

  # A services change that writes nothing (SERVICES-CHECK-APPROVE): Check and approve, on a VM's Services tab, checks
  # main's services file and ansible/ tree as they are now, and once that check is approved applies them. It has no pull
  # request and merges nothing: its file is main's already, as a merged change's is.
  def checks_main? = kind == "services" && files.first.to_h.dig("services", "main") == true

  # A change of main as it is, with nothing to merge: Check and approve's, an allow list's save (ADR 0025), Put it back's, or a sign-in that
  # main has and Cloudflare hasn't (AccessControlRequest#sets_up?).
  def of_main? = checks_main? || kind == "access_list" || puts_back? || sets_up_access?

  def sets_up_access? = kind == "access_control" && files.first.to_h.dig("access_control", "main") == true

  # An instance's Cloudflare Access on main that stopped: another change of it may take its place. One that empties a list, or is of
  # several instances, only takes sign-ins away, which another wouldn't finish.
  def access_to_take_over? = kind == "access_control" && merged? && (failed? || waiting_for_approval?) && access_list.nil? && AccessControl.entries(self).one?

  # Put it back (APPLY-MAIN).
  def puts_back? = kind == "put_back"

  # Put it back for several tenants under one approval (PutBackSeveralRequest): { "name" => nil, "tenants" => their keys,
  # "left_out" => { key => why it has no part in the plan that waits }, "done" => those an earlier apply of it put back }.
  def puts_back_several? = puts_back? && put_back_tenants.any?

  def put_back_tenants = Array(files.first.to_h.dig("put_back", "tenants"))

  def put_back_left_out = files.first.to_h.dig("put_back", "left_out").to_h

  # Those it is about: all but the left out.
  def put_back_kept = put_back_tenants - put_back_left_out.keys

  # Those it still plans and applies.
  def put_back_roots = (put_back_kept - Array(files.first.dig("put_back", "done"))).presence || put_back_kept.presence || put_back_tenants

  # Each of its tenants not put back yet, a left out one too: what is looked at whenever it is planned.
  def put_back_wanted = put_back_tenants - Array(files.first.dig("put_back", "done"))

  # What its planning found, before the plan waits for its approval. as_is: those with nothing to put back, which are done once
  # some of it was applied, and otherwise never had a part in it. Its root is always a tenant that it is about, so a left out one's
  # Activity and open changes don't have it.
  def put_back_found!(left_out:, as_is:)
    values = files.first["put_back"]
    tenants = touched_at ? values["tenants"] : values["tenants"] - as_is
    return if tenants.empty?

    update!(root: (tenants - left_out.keys).first || root, files: [ { "put_back" => values.merge("tenants" => tenants, "left_out" => left_out, "done" => touched_at ? Array(values["done"]) | as_is : []) } ])
  end

  # One that failed once its apply had started: part of it may be done, so it is tried again, or rejected.
  def unfinished_put_back? = puts_back? && failed? && touched_at.present?

  # Why one can't go on now, or nil: a change that is merged and not applied, whose own page finishes it.
  # One for several tenants leaves such a tenant out instead (Runs::SeveralPlans).
  def put_back_refusal = (PutBackRequest.unapplied_words(root) if puts_back? && !puts_back_several?)

  # The list an access_list change saves, or an access_control change empties: { "name", "addresses" }, or nil.
  def access_list = files.find { _1.is_a?(Hash) && _1.key?("access_list") }&.fetch("access_list")

  # The changes checks_main? is true of, in SQL.
  scope :checking_main, -> { where(kind: "services").where("files #> '{0,services,main}' = 'true'::jsonb") }

  # The roles a services change takes out that really uninstall (ServiceCatalog::Entry#uninstalls?, the fleet agent):
  # its apply plays their uninstall before the services (FLEET-AGENT-SERVICE). Recorded when the change is made.
  def uninstalls = kind == "services" ? Array(files.first.to_h.dig("services", "uninstall")) : []

  # Whether it is a services change that removes the fleet agent, whose apply retires the host in Fleet Security.
  def removes_agent? = uninstalls.include?(ServiceCatalog::FLEET_AGENT)

  # The data a services change moves to another disk (MOUNT-MOVE, MountMoveRequest), or nil: { "service", "input", "from" and
  # "to", a volume's name or nil for the system disk, "backup", the run before it }, and what the worker found: "found"
  # { "bytes", "stops" }, and once moved "kept" { "path", "bytes" }, the old copy, with "removed_at" once it is gone.
  def data_move = kind == "services" ? files.first.to_h.dig("services", "move") : nil

  def moves_data? = data_move.present?

  # A move on main whose data hasn't moved, or whose apply stopped after it had.
  def stopped_data_move? = failed? && merged? && moves_data?

  # Main names the new disk and the move isn't done: it is tried again, or moved back (MountMoveRequest).
  def move_to_take_back? = merged? && moves_data? && (failed? || waiting_for_approval?)

  # What the worker notes of a move, gone again once nil. (from, to and backup are nil for a place or a backup it hasn't.)
  NOTED = %w[found kept copying moved turn trying seen].freeze

  def note_data_move!(**values)
    update!(files: files.each_with_index.map { |file, i| i.zero? ? { "services" => file["services"].merge("move" => data_move.merge(values.deep_stringify_keys).reject { |key, value| value.nil? && NOTED.include?(key) }) } : file })
  end

  # A first copy that its worker couldn't drop (the instance stopped answering) goes once the change does, so that it
  # doesn't fill the disk it was for.
  def drop_first_copy!(actor:) = (Runs.remove_old_copy!(change: self, actor:) if !merged? && Runs::DataMove.left_copy?(self))

  # The stopped move, or opening of PostgreSQL (PostgresUse), that this one takes back: its place is taken for good only once this
  # one is on main. One change of a file is open at a time, so while this one is, that one isn't.
  def takes_back = (data_move || reach).to_h["takes_back"]&.then { self.class.find_by(id: _1) }

  # Tried again, it is taken again. False when that isn't possible: it is running itself.
  def take_back_again!(actor:)
    taken = (takes_back || stopped_access)&.lock!
    return true if taken.nil? || merged? || taken.superseded? || taken.applied?
    return false unless taken.move_to_take_back? || taken.use_to_take_back? || taken.access_to_take_over?

    taken.superseded!(by: self, actor:)
    true
  end

  # The one on main whose place this one took and gave back, for a change of Cloudflare Access that never got there.
  def stopped_access = (self.class.pending.where(target_path:).where.not(id:).find(&:access_to_take_over?) if kind == "access_control" && !merged?)

  # What this one was to take back is open again once this one failed or ended unmerged, whatever may still become of this one:
  # main names a move's disk, and the data may be on the other; or main says that others use PostgreSQL, and the next play opens
  # it; or main has a sign-in that Cloudflare hasn't, or the other way round.
  # In the transaction that ends this one, so that one of the two is always open.
  def reopen_taken_back!
    return if merged? || self.class.pending.exists?(target_path:)

    taken_over&.open_again!(self)
  end

  # The merged change whose place this one took, or nil.
  def taken_over
    return unless moves_data? || use || kind == "access_control"

    self.class.where(superseded_by_id: id, state: "superseded", kind:).where.not(merge_sha: nil).find { moves_data? ? _1.moves_data? : _1.kind == "access_control" || _1.use }
  end

  def open_again!(after) = update!(state: "failed", superseded_by: nil, failure: failure.to_s.delete_suffix("Superseded by change ##{after.id}.").strip)

  ACCESS_OFF_MAIN = "Main no longer has it, so it ended. Nothing more was done.".freeze

  # Main has nothing of this merged change of Cloudflare Access any more: it was changed back on GitHub (AccessControl.off_main?). Nothing of it is left to
  # finish. Where main then has what a change had whose place this one took, that one is open again; one in between has ended too.
  # now: { path => its hostnames on main }.
  def end_access_off_main!(now, actor:)
    self.class.transaction do
      lock!
      before = taken_over
      was = state
      update!(state: "superseded", superseded_by: nil, replan_head_sha: nil, failure: ACCESS_OFF_MAIN)
      Audit.record(actor:, action: Audit::Actions::CHANGE_SUPERSEDED, target: self, changes: { "state" => [ was, "superseded" ] })
      next unless before

      AccessControl.off_main?(before, now) ? before.end_access_off_main!(now, actor:) : before.open_again!(self)
    end
  end

  # An instance's changes that move a service's data, under each name it had: none of an earlier instance's, retired since.
  def self.data_moves(instance)
    retired = through_renames(instance) { |name| Generated::Writer.path_for(instance.tenant, name) }.where(kind: "retire", state: "applied").maximum(:id).to_i
    through_renames(instance) { |name| Generated::ServicesFile.path_for(instance.tenant, name) }.where(kind: "services", id: (retired + 1)..).where("files #> '{0,services,move}' IS NOT NULL")
  end

  # The move that main has and the instance hasn't, or not all of it, or nil. Main then says that data is on a volume that
  # may still be on the system disk, whatever became of the change: nothing may delete that disk until it is done.
  # A retire ends it (end_moves_of!).
  def self.unfinished_move(instance)
    data_moves(instance).where.not(merge_sha: nil).order(:merged_at, :id).last&.then { _1 unless _1.applied? }
  end

  # An instance's moves that aren't done end with it, once its retire is applied: another may be made under its name. Their
  # files aren't checked against today's catalog again, as a save would: the instance is gone, whatever they say.
  def self.end_moves_of!(retire, actor:)
    where(root: retire.root, kind: "services", target_path: Generated::ServicesFile.path_for(retire.root, retire.instance_name), state: %w[failed waiting_for_approval superseded])
      .where("files #> '{0,services,move}' IS NOT NULL").where(id: ...retire.id).order(:id).lock.select { |move| !move.superseded? || (move.merged? && move.superseded_by&.kind != "retire" && !move.superseded_by&.applied?) }
      .each do |move|
        said = move.state
        move.update_columns(state: "superseded", superseded_by_id: retire.id, replan_head_sha: nil, failure: "#{move.failure} Superseded by change ##{retire.id}.".strip.first(1000), updated_at: Time.current)
        Audit.record(actor:, action: Audit::Actions::CHANGE_SUPERSEDED, target: move, changes: { "state" => [ said, "superseded" ], "superseded_by" => retire.id })
        move.close_pull!(actor:)
      end
  end

  # The moves of an instance that kept an old copy nobody has removed, under each name it had, and then the copies on its
  # disks that no change made (FoundCopy). A copy on the system disk goes with it at a rebuild.
  def self.kept_copies(instance)
    changes = data_moves(instance).where("files #> '{0,services,move,kept}' IS NOT NULL").order(:id)
    rebuilt = through_renames(instance) { |name| Generated::Writer.path_for(instance.tenant, name) }.where(kind: "rebuild", state: "applied").maximum(:id).to_i
    changes.reject { |change| change.data_move.dig("kept", "removed_at") || (change.data_move["from"].nil? && change.id < rebuilt) } + FoundCopy.on(instance)
  end

  # Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE): a services change that also writes the instance's tunnel file, or
  # deletes it, which Terraform plans and applies beside Ansible (Runs::TunnelWork).
  def tunnel? = kind == "services" && own_files.drop(1).any?

  # The tunnel file's values a services change writes, or nil.
  def tunnel_values = %w[services rename].include?(kind) ? files.find { _1.key?("tunnel") }&.fetch("tunnel") : nil

  # The DNS records a services change takes over from another tunnel (TUNNEL-ROUTE-TAKEOVER), as Cloudflare had them when it was
  # planned: { hostname => { "record" => their import ID, "from" => the target they had } }. The worker finds them.
  def takes_over = tunnel_values.to_h["takeovers"].to_h.slice(*Array(tunnel_values.to_h["taking"]))

  # The records of the root's own whose routes this change removes, taken over before or in another zone than the tunnel's
  # (TUNNEL-ZONES): the same, with "kept", whether the record is left as it is, since it points to another tunnel again ("now") or
  # its zone isn't one the token can edit any more ("unreached").
  def leaves_records = tunnel_values.to_h["leaving"].to_h

  # The zone of a route's record, by name: the tunnel's, or another that the route is in (TUNNEL-ZONES).
  def tunnel_zone(hostname) = tunnel_values.dig("zones", hostname, "name") || tunnel_values.fetch("dns_zone")

  # A merged takeover whose apply stopped: Plan again finishes it, or a change that removes its routes takes its place
  # (ServicesRequest#stopped_takeover).
  def stopped_takeover? = failed? && merged? && takes_over.any?

  # The changes of these roots whose routes are on main while their records may not have moved: merged, never applied, and
  # still what wrote their tunnel's file. Superseded ones too, until the change that takes the routes out is merged.
  def self.unfinished_takeovers(roots)
    where(kind: "services", root: roots).where.not(merged_at: nil).where.not(state: "applied").order(:id)
      .select { |change| change.takes_over.any? && ServicesRequest.tunnel_change_on_main(change.root, change.instance_name) == change && !change.tunnel_retired? }
  end

  # Whether a retire of its instance took its tunnel's file off main since: the import went with it.
  def tunnel_retired? = self.class.where(kind: "retire", root:, merged_at: merged_at..).any? { _1.instance_name == instance_name && _1.deletes_tunnel? }

  # The takeovers a retire's apply ends: those of its instance that stopped, also one that was planned again and waits.
  def stopped_takeovers_retired
    return [] unless kind == "retire" && deletes_tunnel?

    self.class.where(kind: "services", state: %w[failed waiting_for_approval], target_path: Generated::ServicesFile.path_for(root, instance_name)).select(&:stopped_or_retried_takeover?)
  end

  # Merged and planned again, or stopped.
  def stopped_or_retried_takeover? = merged? && !applied? && takes_over.any?

  # Whether Terraform has nothing to do for its tunnel, as its last plan found (Runs::TunnelWork#settled?).
  def tunnel_settled? = tunnel_values.to_h["settled"] == true

  # Those of these that this change could finish unseen: there may be several in a root. Not the takeover itself, one that takes its routes out, or a
  # retire of its instance, whose tunnel file goes, and the import with it.
  def unfinished_takeovers = self.class.unfinished_takeovers(roots).reject { _1 == self || ends_takeover?(_1) }

  def ends_takeover?(open)
    return open.root == root && open.instance_name == instance_name if kind == "retire" && deletes_tunnel?

    open.target_path == target_path && (open.takes_over.keys - leaves_records.keys).empty?
  end

  # Why this change must wait for one of them, or nil.
  def unfinished_takeover_refusal(open = unfinished_takeovers.first)
    return unless open

    hosts = open.takes_over.keys.to_sentence
    return "Change ##{open.id} hasn't finished moving #{hosts} to #{open.instance_name}'s tunnel: finish it first, or remove the route there" unless open.superseded?
    return "Change ##{open.superseded_by_id} takes #{hosts} off #{open.instance_name}'s tunnel: finish it first" if open.superseded_by&.then { OPEN.include?(_1.state) }

    "#{hosts} hasn't moved to #{open.instance_name}'s tunnel: remove its route there first"
  end

  # Whether it is a services change that removes Cloudflare Tunnel: its apply stops cloudflared, then Terraform destroys the tunnel.
  def removes_tunnel? = uninstalls.include?(ServiceCatalog::TUNNEL)

  # Whether it is a services change that removes the GitHub runner (RUNNER-REGISTRATION-SCOPE): its apply deregisters
  # every runner (github_runner_remove.yml) before the services.
  def removes_runner? = uninstalls.include?(ServiceCatalog::RUNNER)

  # The GitHub runner's inputs on main that a services change replaces or removes, or nil (ServicesRequest#runner_before):
  # its apply mints the removal tokens for the target they name.
  def runner_before = kind == "services" ? files.first.to_h.dig("services", "runner_before") : nil

  # Whether a services change installs, changes or removes the GitHub runner: only its apply mints the runners' tokens.
  def runner_change? = kind == "services" && files.first.to_h.dig("services", "runner_change") == true

  # Whether the change deletes the instance's tunnel file: a Remove of Cloudflare Tunnel, or a retire.
  def deletes_tunnel? = %w[services retire].include?(kind) && files.drop(1).any? { _1["delete"] == Generated::TunnelFile.path_for(root, instance_name) }

  # Whether a retire deletes its instance's Cloudflare Access file too (owner, 2026-12-17).
  def deletes_access_control? = kind == "retire" && files.drop(1).any? { _1["delete"] == Generated::AccessControlFile.path_for(root, instance_name) }

  # The catalog a services change is checked against: as the worker last recorded it from main (StoredCatalog).
  def services_catalog = StoredCatalog.catalog || raise(ServiceCatalog::Invalid, "no catalog recorded yet: wait for a plan of a tenant's root")

  # A Fleet Security run failed (Runs::FleetCmdbWork, or the worker stopped under it): the change says why and offers to try
  # again. A failed retire leaves the applied change as it is: the VM is gone, or its agent uninstalled, either way.
  def fleet_failed!(message)
    self.class.where(id:, fleet_state: "retiring").update_all(fleet_state: "retire_failed", fleet_note: message.to_s.first(1000), updated_at: Time.current).positive?
  end

  # Whether something has its name now (ChangeHistory).
  def name_in_use? = ChangeHistory.new([ self ]).name_in_use?(self)

  # A retire's Fleet Security run ended: retired, absent (no host with the hostname) or by_hand, with its note. False if
  # the change moved on meanwhile.
  def fleet_done!(state, note)
    raise ArgumentError, "#{state} doesn't end a retire" unless %w[retired absent by_hand].include?(state)

    self.class.where(id:, fleet_state: "retiring").update_all(fleet_state: state, fleet_note: note.to_s.first(1000), updated_at: Time.current).positive?.tap { reload }
  end

  # An applied retire retires its host in Fleet Security, once the VM is gone (ADR 0015): the instance's stored host, by id,
  # and no other. So does an applied Remove of the fleet agent, once Ansible has uninstalled it (FLEET-AGENT-SERVICE). The
  # apply starts it. The change's page offers it again after it failed, or when Fleet Security wasn't set up, but never while
  # an instance or a pending change has a retired VM's name again (review R107-B1): its new host isn't this one, and
  # Fleet Security's answers are about hosts as they are now; nor, for a Remove, once the VM's host is another (the agent
  # installed again since).
  # A Remove's starts while its apply runs, as soon as Ansible has uninstalled the agent.
  def fleet_retire? = fleet_kind? && fleet_state.nil? && (applied? || (removes_agent? && applying?))

  # A Remove's again even when the rest of its apply failed: the agent was uninstalled first.
  # history: a list's, which has read it for all its changes.
  def fleet_retire_again?(history = ChangeHistory.new([ self ]))
    return false unless fleet_kind? && ([ nil, "retire_failed", "unchecked" ].include?(fleet_state) || fleet_lost?)
    return applied? && !history.name_in_use?(self) if kind == "retire"

    (applied? || (failed? && fleet_state.present?)) && history.same_host?(self)
  end

  # Its Fleet Security run ended without saying what became of the host.
  def fleet_lost? = fleet_state == "retiring" && fleet_run.present? && fleet_run.finished?

  def fleet_kind? = kind == "retire" || removes_agent?

  # again: from the change's page, so the name must be free too.
  def retire_fleet_host!(actor:, again: false)
    self.class.transaction do
      lock!
      next false unless again ? fleet_retire_again? : fleet_retire?

      unless Integrations::FleetCmdb.ready?
        update!(fleet_state: "unchecked", fleet_note: "Fleet Security isn't set up in Settings, Integrations, " \
                                                       "so the console couldn't retire #{instance_name}'s host. Set it up and retire it here again, or retire it in Fleet Security.")
        next false
      end
      update!(fleet_state: "retiring", fleet_note: nil)
      update!(fleet_run: Runs.start!(job_type: "fleet_retire", parameters: { tenant: root, change_request: id }, actor:))
      true
    end
  end

  # Creates the change and starts its first run, the propose run, in one transaction. Raises ActiveRecord::RecordInvalid
  # or Runs::Refused with nothing created.
  # audit: more values for the audit entry, such as a fleet agent change's old and new versions.
  # The parameter a kind's propose and apply runs name the root by: root for Terraform's (which may plan
  # the network project), tenant for Ansible's.
  def self.root_parameter(kind) = PROPOSE_JOB[kind] == "propose" ? :root : :tenant

  # Raises Held, with nothing created, when a move holds one of its roots (MoveChange#not_held). extra: a move's
  # source_root and move_restore, or a tidy or revert's move_change_request.
  def self.propose!(root:, title:, files:, actor:, kind: "request", audit: {}, **extra)
    transaction do
      Image.lock_use!
      change = new(root:, title:, files:, kind:, **extra, **requested_by(actor))
      raise Held, change.errors[:root].first if !change.valid? && change.errors[:root].any? { _1.match?(/ is held by (?:move|rename) #|\AFinish detaching /) }

      change.save!
      change.update!(branch: "console/change-#{change.id}")
      Audit.record(actor:, action: Audit::Actions::CHANGE_PROPOSED, target: change, changes: { "files" => change.paths }.merge(audit))
      change.supersede_earlier!(actor:)
      Runs.start!(job_type: PROPOSE_JOB[kind], parameters: { root_parameter(kind) => root, change_request: change.id }, actor:)
      change
    end
  end

  # The newest run started for this change (a plan, an apply or a Fleet Security step), which the page links first. Found by
  # its parameters, not the plan_run and apply_run columns: a plan is attached only when it finishes, so while Plan
  # again runs the newest run is the new plan, not the failed apply.
  def latest_run = Run.where("parameters->>'change_request' = ?", id.to_s).order(:id).last

  # A rebuild's backup (VOLUME-REBUILD; review of #359), as its change page shows it: the backup run it was opened from,
  # :skipped, or nil (none on, or not a rebuild).
  def rebuild_backup
    return nil unless kind == "rebuild"

    said = AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED, target_type: "ChangeRequest", target_id: id).pick(Arel.sql("changeset ->> 'backup'"))
    return :skipped if said == "skipped"

    said.to_s[/\Arun (\d+)\z/, 1]&.then { Run.find_by(id: _1) }
  end

  # A rebuild's runs after its apply (VOLUME-REBUILD): its volumes run, then its services install.
  def after_runs = Run.where(job_type: %w[volumes service_install], root:).where("parameters->>'change_request' = ?", id.to_s)

  def self.requested_by(actor)
    Run.starter_columns(actor).transform_keys { _1.to_s.sub("started_by", "requested_by").to_sym }
  end

  # Whether the plan with this fingerprint is the one that waits for approval now.
  def waiting_with?(plan_hash)
    waiting_for_approval? && plan_hash.is_a?(String) && plan_hash.present? && ActiveSupport::SecurityUtils.secure_compare(plan_hash, self.plan_hash.to_s)
  end

  # Approves the plan waiting now, binding the approval to it: its fingerprint, the commit it was made from and, before
  # the merge, main's commit under it. Starts the apply run. The caller has checked a second factor (FR-S.2).
  # Returns false when there is nothing to approve (approved, rejected or replanned elsewhere since the page loaded).
  # power_off: the operator confirmed the VM may be powered off, which a plan changing vCPU or memory needs (FR-2.3).
  def approve!(actor:, plan_hash:, power_off: false)
    self.class.transaction do
      lock!
      next false unless waiting_with?(plan_hash)
      next false if needs_power_off && !power_off
      next false if kind == "tidy" && !tidy_plans_empty?
      next false if volume_in_use || rebuild_unconfirmed || unreached_check || rename_refusal || put_back_refusal || system_refusal || stranger_refusal || reach_refusal
      if kind == "tenant_root" # its refusals again, under the request lock (LEGACY-TENANT-DELETE)
        RequestLock.take
        next false if root_deletion_refusal
      end

      update!(state: "applying", approved_plan_hash: plan_hash, approved_head_sha: head_sha, approved_base_sha: base_sha,
              approved_by_label: actor.email, approved_at: Time.current, failure: nil)
      run = Runs.start!(job_type: APPLY_JOB[kind], parameters: { self.class.root_parameter(kind) => root, change_request: id }, actor:)
      update!(apply_run: run)
      Audit.record(actor:, action: Audit::Actions::CHANGE_APPROVED, target: self,
                   changes: { "plan_hash" => plan_hash, "commit" => head_sha, "pull_request" => pr_number })
      true
    end
  end

  # Whether its apply waits before the merge (Runs::ApplyJob#await_checks!): for CI, or for an earlier apply on its root
  # ("behind"), or for a reboot in its roots ("reboot"), merged already or not. The run's ci_wait says which; nil when it
  # doesn't wait.
  def apply_wait
    return nil unless applying? && apply_run&.running?

    apply_run.ci_wait&.fetch("state")&.then { _1 if !merged? || %w[reboot switch docker runs].include?(_1) }
  end

  def waiting_for_ci? = apply_wait.present?

  # Approved, its apply parked while it waits before the merge (Runs::ApplyJob#await_checks!): nothing is merged, so it
  # may still be rejected (review of #253).
  def rejectable_while_waiting? = applying? && !merged? && apply_run&.parked?

  # Why it can't be rejected any more, in words for its page, or nil: main has it, and what it began is only ended by finishing it, or by
  # its own way back (a move's Revert, moving the data back, taking PostgreSQL back, another change of the instance's Cloudflare Access:
  # access_to_take_over?). Rejected, the rest of it would be done unsaid, by
  # the next change that applies main: rules that aren't there yet, PostgreSQL's port (PostgresUse), a sign-in or its loss, a hostname whose sign-in isn't there
  # (Runs::SignInFirst), or what a port that main has closed already still has open (closed_on_main?).
  def merged_reject_refusal
    return unless merged?

    "It has started, so it can't be rejected." if %w[move rename volume_detach access_control].include?(kind) || moves_data? || opens_reach? || use || sign_in_left? || closed_on_main?
  end

  def reject!(actor:)
    self.class.transaction do
      lock!
      next false if merged_reject_refusal
      next false if unfinished_save? # some root may have its addresses: approve it, or save the list again (ADR 0025)
      next false if rejecting?
      next reject_detach!(actor) if detach? && pr_number
      next false unless waiting_for_approval? || replan? || put_back? || unfinished_put_back? || (stopped = stop_waiting_apply!(actor))
      if kind == "rename" && pr_number # GitHub is asked first (RenameChange#ask_to_reject!)
        update!(state: "waiting_for_approval", **APPROVAL_CLEARED) if stopped
        next ask_to_reject!(actor)
      end

      update!(state: "rejected", ended_by_label: actor.email, failure: nil, replan_head_sha: nil, joined_from: nil)
      Tenant.release!(self)
      Audit.record(actor:, action: Audit::Actions::CHANGE_REJECTED, target: self, changes: { "pull_request" => pr_number })
      close_pull!(actor:)
      drop_first_copy!(actor:)
      reopen_taken_back!
      true
    end
  end

  # A Detach's (DetachChange): merged, it can only be finished. Stopped while its apply waited, it waits for approval again
  # until GitHub has said that its pull request is closed.
  def reject_detach!(actor)
    return false if merged?
    return ask_to_reject_detach!(actor) if detach_rejectable?
    return false unless stop_waiting_apply!(actor)

    update!(state: "waiting_for_approval", **APPROVAL_CLEARED)
    ask_to_reject_detach!(actor)
  end

  # Ends the parked apply run, under its row lock: its job, back, then finds it ended and stops (Run#unpark!). False when
  # the run isn't parked now (its job is looking at CI this moment, or it has moved on to the merge).
  def stop_waiting_apply!(actor)
    return false unless applying? && !merged? && apply_run

    run = Run.lock.find(apply_run_id)
    return false unless run.parked?

    RunLog.new(run).console("Stopped: #{actor.email} rejected the change while the apply waited. Nothing was merged.")
    run.update_columns(parked_until: nil, ci_wait: nil, summary: nil)
    run.finish!("cancelled", reason: "rejected", actor:)
  end

  # The values the console generated an instance's file with, as main has it: the last change merged for that file, by
  # when it merged, or what its root's last plan found in main's file, when it is in the generated form
  # (Instance#file_values) and read after that merge: a hand-written file converted in a pull request whose plan shows
  # no changes, for one. nil for a hand-written file, and after a retire until a plan finds a file by that name again. Resize and Move write them
  # again with the new size or network (P2-RESIZE-RETIRE, R91-3).
  # A plan that read main after the last merge is newer than that change's values, so its reading wins.
  # last: the instance's last merged change, when the caller has read it already (Tenant.placed_among).
  # Values from before VM-DNS-ZONE have no dns_zone, and can't render a file now: nil until a plan reads the converted file.
  def self.generated_values(instance, last: last_merged(instance))
    values = last_generated_values(instance, last:)
    values if values&.key?("dns_zone")
  end

  # The same, from before VM-DNS-ZONE too: what Generated::DnsZoneConversion renders again with the zone.
  def self.last_generated_values(instance, last: last_merged(instance))
    seen_since = last.nil? || (instance.observed_at && instance.observed_at > last.merged_at)
    return instance.file_values if seen_since && instance.instance_file && instance.file_values
    return last.files.first["write"] if last && last.kind != "retire"

    nil
  end

  # The request that created the instance's VM, when the console did: whether its image grows a disk by itself
  # (guest_grows_disk, review R91-4), which its apply copies to the instance (instances.guest_grows_disk).
  def self.creating_request(instance)
    last = last_merged(instance)
    last && last.kind != "retire" ? merged_newest_first.find_by(target_path: last.target_path, kind: "request") : nil
  end

  # The instance's pending change (open, or merged and not applied), or nil: its file's, or its rename, whose file is the
  # new name's (INSTANCE-RENAME).
  def self.pending_for(instance) = instance.instance_file && (pending.find_by(target_path: [ instance.instance_file, *[ Generated::InstanceKeyFile, Generated::OldKeysFile ].map { _1.path_for(instance.tenant, instance.name) } ]) || pending.find_by(kind: "rename", root: instance.tenant, renamed_from: instance.name))

  # The change that writes or deletes a retired instance's volumes file (VOLUME-DISKS) and isn't finished with it, or
  # nil: a retire of that name, or an Attach of one of its volumes.
  def self.pending_volumes_file(root, name) = pending.where(root:).where("files @> ?", [ { volumes: { name: } } ].to_json).order(:id).first

  # The open volume change on an instance (an Add, Attach, Grow or Delete whose file is its instance file, or a rebuild,
  # which shuts it down and replaces it), but except's, or nil. While one is open, the volumes step isn't started on the
  # instance by hand or by a plan (review of #358): a Delete may have unmounted its volume, or a Grow or a rebuild be
  # shutting the instance down.
  def self.open_volume_change(root, name, except: nil)
    pending.where(root:, kind: VOLUME_KINDS + VOLUME_PATH_KINDS + [ "rebuild" ]).where.not(id: except).order(:id).find { _1.instance_name == name }
  end

  def self.last_merged(instance) = instance.instance_file && merged_newest_first.find_by(target_path: instance.instance_file)

  # The instance's access policies as main has them (ACCESS-POLICIES): the state the last merged change that wrote or
  # deleted its access file left, or nil when there is none or that change deleted the file. A change of any kind
  # counts: an access change, a move or its revert (TENANT-MOVE), or the console's move by hand (ConsoleMove), each
  # with an "access" entry for the name. A pending one is the change open now.
  #
  # A migration into its tenant's file (ACCESS-PORTS, AccessMigration) deletes it: merged after that last change, there's
  # nothing on main.
  def self.access_state(instance)
    last = merged_newest_first.touching_access_of(instance.name).first
    return nil if last.nil? || migrated_after?(migrated_paths, instance.name, last.merged_at)

    last.access_state_for(instance.name)
  end

  # The VMs' access files merged migrations deleted (ACCESS-PORTS), with when: { path => merged_at }.
  def self.migrated_paths
    where(kind: "access_migrate").where.not(merged_at: nil).each_with_object({}) do |change, paths|
      change.files.drop(1).each { |file| paths[file["delete"]] = [ paths[file["delete"]], change.merged_at ].compact.max }
    end
  end

  # Whether a merged migration deleted name's access file after at.
  def self.migrated_after?(migrated, name, at) = migrated[Generated::AccessFile.path_for(name)]&.then { _1 > at } || false

  # Each VM's access file as main has it, newest first: [name, state, merged_at] per name, a change of any kind counting
  # as for access_state, and a file a merged migration deleted since left out.
  def self.merged_access_entries
    migrated = migrated_paths
    merged_newest_first.touching_access.flat_map { |change| change.access_entries.map { [ *_1, change.merged_at ] } }.uniq(&:first)
                       .reject { |name, _state, at| migrated_after?(migrated, name, at) }
  end

  # Every VM's own access file as main has it, by VM name: a file deleted since, by its last change or a merged
  # migration (ACCESS-PORTS), has none.
  def self.access_states_on_main
    merged_access_entries.each_with_object({}) { |(name, state, _at), held| held[name] = state if state }
  end

  # Per-VM access changes (ACCESS-POLICIES), not a tenant's file's (ACCESS-PORTS).
  def self.vm_access = where(kind: "access").where.not("target_path LIKE ?", "tf-config/projects/network/access\\_tenant\\_%")

  # A tenant's access file (ACCESS-PORTS) as main has it: the state the last merged change that wrote or deleted it left (a
  # migration's, an access change's, or the rename's of an instance its rules name), or nil when it has none.
  def self.tenant_access_state(key) = touching_tenant_access(key).on_main_still.merged_newest_first.first&.tenant_access_for(key)

  # Not one whose rules main dropped again before they were applied (ChangeReach#end_off_main!).
  scope :on_main_still, -> { where("change_requests.reach->>'off_main' IS NULL") }

  # Its open change, or one merged and not applied.
  def self.pending_tenant_access(key) = touching_tenant_access(key).holding_rules.first

  # Changes of tenants' access files (ACCESS-PORTS).
  def self.tenant_access = where(kind: %w[access access_migrate]).where("target_path LIKE ?", "tf-config/projects/network/access\\_tenant\\_%")

  # Every change that writes or deletes a tenant's access file, or any tenant's: those, and renames (INSTANCE-RENAME).
  def self.touching_tenant_access(key = nil)
    own = key ? tenant_access.where(target_path: Generated::TenantAccessFile.path_for(key)) : tenant_access
    own = own.or(where(kind: [ "rename", "tenant", "rail_move", *ChangeReach::KINDS ]).where("files @> ?", [ { tenant_access: { tenant: key }.compact } ].to_json))
    # The drop of a rail that had its last rules (RailDrop), or a port's that had (PostgresUse).
    own.or(where(kind: %w[tenant rail_move services]).where(key ? [ "files @> ?", [ { delete: Generated::TenantAccessFile.path_for(key) } ].to_json ] : [ "jsonb_path_exists(files, ?::jsonpath)", '$[*].delete ? (@ starts with "tf-config/projects/network/access_tenant_")' ]))
  end

  # The state this change leaves each tenant's access file in: { tenant => state, or nil when it deletes it }.
  def tenant_access_entries
    written = files.filter_map { _1["tenant_access"] }.to_h { [ _1["tenant"], _1["state"] ] }
    gone = %w[tenant rail_move services].include?(kind) ? files.last["delete"].to_s : target_path.to_s
    written.empty? && (match = Generated::TenantAccessFile::PATH.match(gone)) ? { match[:tenant] => nil } : written
  end

  def tenant_access_for(key) = tenant_access_entries[key]

  # Every tenant's access file as main has it: { tenant => state }, one query.
  def self.tenant_access_states_on_main
    touching_tenant_access.on_main_still.merged_newest_first.to_a.each_with_object({}) { |change, states| states.reverse_merge!(change.tenant_access_entries) }.compact
  end

  # Every tenant's access file as main has it, and as its open change, or one that keeps its rules after a failure, would
  # leave it: { tenant => [states] }.
  def self.tenant_access_states
    open = (touching_tenant_access.holding_rules.to_a + unprepared_tenant_accesses).flat_map { _1.tenant_access_entries.to_a }
    (tenant_access_states_on_main.to_a + open).each_with_object(Hash.new { |h, k| h[k] = [] }) { |(key, state), states| states[key] << state if state }
  end

  # Changes that write or delete a VM's access file: an access change of the file, or any change whose files hold an
  # "access" entry for the name.
  def self.touching_access_of(name)
    where(kind: "access", target_path: Generated::AccessFile.path_for(name)).or(where("files @> ?", [ { "access" => { "name" => name } } ].to_json))
  end

  # Every change that writes or deletes a VM's own access file (not a tenant's, ACCESS-PORTS).
  def self.touching_access = vm_access.or(where("files @> ?", [ { "access" => {} } ].to_json))

  # The VM names whose access file this change writes or deletes, with the state it leaves (nil: deleted).
  def access_entries
    entries = files.filter_map { |file| file["access"].is_a?(Hash) ? [ file["access"]["name"], file["access"]["state"] ] : nil }
    entries.empty? && kind == "access" ? [ [ instance_name, nil ] ] : entries
  end

  # The state this change leaves name's access file in, or nil when it deletes it or doesn't touch it.
  def access_state_for(name) = access_entries.find { _1.first == name }&.last

  # A tenant's changes (PROJECT-PAGES, TENANT-RENAME): its own root's, moves out of it (TENANT-MOVE), its network's (the network project's tenant
  # changes naming it) and its VMs' access changes (the network project's, one file per VM name).
  def self.for_tenant(key, names)
    where(root: key).or(where(source_root: key)).or(where(kind: "tenant").where("files -> 0 -> 'tenants' ->> 'tenant' = ? OR files -> 0 -> 'tenant_root' ->> 'tenant' = ?", key, key))
                   .or(where(kind: "access", target_path: names.map { Generated::AccessFile.path_for(_1) }))
                   .or(touching_tenant_access(key)).or(putting_back(key)).or(where("change_requests.online ->> 'tenant' = ?", key))
  end

  # The changes that put this tenant back, alone or with others, but those that left it out.
  def self.putting_back(key)
    said = "change_requests.files -> 0 -> 'put_back'"
    where(kind: "put_back").where(<<~SQL.squish, key:)
      CASE WHEN #{said} -> 'tenants' IS NULL THEN change_requests.root = :key
           ELSE jsonb_exists(#{said} -> 'tenants', :key) AND NOT COALESCE(jsonb_exists(#{said} -> 'left_out', :key), FALSE) END
    SQL
  end

  def self.pending_access(instance) = pending.find_by(target_path: Generated::AccessFile.path_for(instance.name))

  # Whether a new operation joins an access change (ACCESS-V3, TenantAccessRequest): one not approved yet. Waiting for
  # approval, with its pull request open and planned (its branch's head known); being prepared by a run that takes what
  # joins meanwhile (joined_from's operations); or one that couldn't be prepared, which holds rules nothing else has. Any
  # other open change is refused.
  def self.joinable?(change)
    return false if change.nil? || change.merged? || change.exposure # one port's, which its approval names

    (change.waiting_for_approval? && change.pr_number.present? && change.head_sha.present?) || (change.proposing? && change.joined_from.to_h.key?("operations")) || change.replan?
  end

  # A tenant's rules that couldn't be prepared: not pending, but a new change of the file would leave them behind.
  def self.unprepared_tenant_access(key)
    unprepared_tenant_accesses(key).last
  end

  def self.unprepared_tenant_accesses(key = nil)
    # Not a port's that couldn't be exposed or closed: asking for it again is all there is to it.
    touching_tenant_access(key).where(kind: "access", state: "failed", merge_sha: nil, approved_at: nil, exposure: nil).order(:id).select(&:replan?)
  end

  # Every instance's access state as main has it, and as each open access change would leave it: { name => [states] }.
  # A change of any kind counts, as for access_state; a file a merged migration deleted since is left out of main's.
  def self.access_states
    merged = merged_access_entries.map { _1.first(2) }
    (merged + pending.touching_access.flat_map(&:access_entries)).each_with_object(Hash.new { |h, k| h[k] = [] }) do |(name, state), states|
      states[name] << state if state
    end
  end

  # A change merged but not applied plans main again, then waits for a new approval. So does one whose apply stopped
  # around the merge: its propose run asks GitHub whether the merge happened (review R88-2). And one whose first plan was
  # refused for something outside it, main's network project not applied (replan?): its pull request's head is planned
  # again (CHANGE-PR-CLEANUP).
  # Not a merged move: Resume continues it from its first step not done (MoveChange#resume?).
  # An allow list's save whose apply ran (ADR 0025) is planned again too, to finish it: some of its roots may have applied.
  def plan_again? = !legacy? && failed? && (merged? || (pr_number.present? && (approved_at.present? || replan_head_sha.present?)) || unfinished_save? || unfinished_put_back? || replan?) && !(%w[move rail_move].include?(kind) && merged?) && !passed_on?

  # An allow list's save whose apply ran but didn't finish (ADR 0025): a root may have applied the new addresses while
  # the console still has the old ones.
  def unfinished_save? = kind == "access_list" && apply_run_id.present? && !applied?

  # Each allow list whose latest save to reach its apply didn't finish: { name => change }. Until it does, a plan of a
  # root that uses the list is refused (Runs::TerraformWork#access_env), so no root goes back to the old addresses
  # unseen; Plan again on the change, or a new save, finishes it.
  def self.unfinished_saves
    where(kind: "access_list").where.not(apply_run_id: nil).order(:id).group_by { _1.access_list["name"] }.transform_values(&:last).select { _2.unfinished_save? }
  end

  # Plan again plans its pull request's head again: nothing merged or approved, and its plan refused for something
  # outside it (Runs::Failure#plan_again?). Or a tenant's rules that aren't all on its branch yet (joined_from): they are
  # written there first. It may be rejected instead, which closes its pull request.
  def replan? = failed? && !merged? && approved_at.nil? && ((pr_number.present? && replan_head_sha.present?) || joined_from.present?)

  # Why a services change that waits can't be approved, or nil: its check never got into the instance, so it says nothing
  # of what the apply would do. The worker no longer puts one up for approval (Runs::ServiceProposeJob); one it did
  # before may still wait.
  def unreached_check
    return nil unless kind == "services" && waiting_for_approval? && plan_run

    Runs::Reach.problem(plan_run)&.then { Runs::Reach.words(_1, instance_name) }
  end

  # Such a change is checked again as it is, rather than made again (plan_again!).
  def recheck? = unreached_check.present?

  # Whether the change can still go on with its pull request (CHANGE-PR-CLEANUP): open, merged and pending, or offering
  # Plan again or Resume. Its pull request is never closed while it can.
  def pull_live? = OPEN.include?(state) || pending? || plan_again? || resume?

  # A tidy change's plans, each root's "No changes." (owner, 2026-12-13): approved without a second factor, and never
  # with anything to apply.
  def tidy_plans_empty? = plan_run&.summary == roots.map { "#{_1}: No changes." }.join(" ")

  # A worker run closes its pull request on GitHub (Runs::PullCloseJob), for a change closed unmerged, of any kind: only
  # the worker holds GitHub's token. Nothing for a change with no pull request, merged, or still able to go on
  # (pull_live?). Returns the run, or nil.
  def close_pull!(actor:)
    return nil unless pr_number && !merged? && !pull_live?

    Runs.start!(job_type: "pull_close", parameters: { change_request: id }, actor:)
  end

  # What the console says on a pull request it closes (CHANGE-PR-CLEANUP): why the change can't go on, and for a
  # superseded one the change that took its place, with its pull request when it has one by then.
  def pull_close_note
    why = if superseded? && (later = superseded_by)
      "superseded by #{later.pr_number ? "##{later.pr_number} (change ##{later.id})" : "change ##{later.id}"}"
    elsif rejected? || rejecting? then "rejected in the console"
    else "#{state} and can't go on"
    end
    "#{Integrations::Github::CLOSE_MARK}: change ##{id} was #{why}. Nothing of it was merged; its branch is left as it is."
  end

  # Earlier changes of the same file that failed unmerged, of a kind a later change supersedes (SUPERSEDABLE_KINDS): this
  # change takes their place (CHANGE-PR-CLEANUP). Each is marked superseded, audited, and its pull request closed by a
  # worker run. A new change of the file is only made once no earlier one is pending (the database's one pending change
  # per file), so these can't go on as they are: one whose Plan again was still offered had its pull request built on an
  # older main. Not an approved one (review of #273): its apply stopped around the merge, so whether it merged is
  # unknown until Plan again asks GitHub, or the sweep finds its pull request still open (supersede_passed!). Check and
  # approve's change (checks_main?) and Put it back's have nothing to merge, so they are superseded approved or not. Returns them.
  def supersede_earlier!(actor:)
    return [] unless SUPERSEDABLE_KINDS.include?(kind)

    failed = self.class.where(target_path:, kind: SUPERSEDABLE_KINDS, state: "failed", merge_sha: nil)
    failed.where(approved_at: nil).or(failed.checking_main).or(failed.where(kind: "put_back")).where(id: ...id).order(:id).lock.map do |earlier|
      earlier.superseded!(by: self, actor:)
      earlier
    end
  end

  # Marks this failed, unmerged change superseded by a later change of its file, and closes its pull request, unless the
  # caller closes it (close: false, the sweep).
  def superseded!(by:, actor:, close: true)
    said = failure.to_s.strip
    said += "." unless said.empty? || said.end_with?(".")
    was = superseded? ? state_previously_was : state # its file's one place among the open changes was given up first
    update!(state: "superseded", superseded_by: by, replan_head_sha: nil, joined_from: nil, failure: "#{said} Superseded by change ##{by.id}.".strip.first(1000))
    Audit.record(actor:, action: Audit::Actions::CHANGE_SUPERSEDED, target: self, changes: { "state" => [ was, "superseded" ], "superseded_by" => by.id })
    close_pull!(actor:) if close
    mount_by_run!(actor:) if unmounted?
  end

  # Failed, unmerged changes that a later change of the same file has passed (CHANGE-PR-CLEANUP): those made before
  # superseding was recorded, such as changes #13 and #15 on stg-shadetree's access file. Each is superseded by the first
  # change after it. An approved one, whose merge is otherwise unknown, only when GitHub has just listed its pull request
  # open (open: the open pull requests' numbers), so not merged (review of #273), or one of main as it is, which has nothing
  # to merge (SERVICES-CHECK-APPROVE, APPLY-MAIN). The sweep closes their pull requests
  # itself, so no pull_close run is started. Returns them.
  def self.supersede_passed!(actor:, open:)
    where(kind: SUPERSEDABLE_KINDS, state: "failed", merge_sha: nil).order(:id).filter_map do |earlier|
      next if earlier.approved_at && !earlier.of_main? && !open.include?(earlier.pr_number)

      later = where(target_path: earlier.target_path).where("id > ?", earlier.id).order(:id).first or next
      transaction do
        earlier.lock!
        next unless earlier.failed? && !earlier.merged?

        earlier.superseded!(by: later, actor:, close: false)
        earlier
      end
    end
  end

  # The failed changes plan_again? is true of, in SQL (the top bar's bell, TOPBAR-BELL).
  scope :plan_again, -> { where(state: "failed").where.not(kind: LEGACY_KINDS).where("merge_sha IS NOT NULL OR (pr_number IS NOT NULL AND (approved_at IS NOT NULL OR replan_head_sha IS NOT NULL)) OR (kind = 'access_list' AND apply_run_id IS NOT NULL) OR (kind = 'put_back' AND touched_at IS NOT NULL) OR (joined_from IS NOT NULL AND approved_at IS NULL)") }

  # Failed with nothing of it left to try again: nothing happened, and it is over once it is made again or dismissed
  # (UX-UNDER-WAY). ChangePage#unanswered? says whether it still can be made.
  scope :unanswered, -> { where(state: "failed", dismissed_at: nil).where.not(kind: LEGACY_KINDS).where.not(id: plan_again.select(:id)) }

  def unanswered? = stopped_for_good? && dismissed_at.nil?

  # Read, and nothing more to do. The mark says nothing of a change that goes on again, or that can.
  def dismissed? = stopped_for_good? && dismissed_at.present?

  # Nothing was done, and its instance's power isn't to be confirmed: nobody has anything to look after.
  def left_nothing? = untouched? && volume_powered_off_at.nil?

  # Read, and not to be made again (ChangePage#dismissable?). It changes nothing else.
  def dismiss!(actor:)
    self.class.transaction do
      lock!
      next false unless ChangePage.new(self).dismissable?

      update_columns(dismissed_at: Time.current, dismissed_by_label: actor.email) # one from before a rule its files break now, too
      Audit.record(actor:, action: Audit::Actions::CHANGE_DISMISSED, target: self)
      true
    end
  end

  def plan_again!(actor:)
    self.class.transaction do
      RequestLock.take if replan? # no request takes its names in between
      lock!
      again = recheck?
      next false if put_back? || !(plan_again? || again) || rejecting?
      # Unmerged, a later change of its file may be pending meanwhile (an approved change whose merge is unknown isn't
      # superseded by it): that one goes first.
      next false unless take_back_again!(actor:)
      next false if !merged? && self.class.pending.where(target_path:).where.not(id:).exists?
      next false if replan? && HostnameUse.refusal(self)

      rules = replan? && joined_from.nil? && self.class.tenant_access.exists?(id:, kind: "access")
      update!(state: "proposing", failure: nil, dismissed_at: nil, dismissed_by_label: nil, **(again && !merged? && !checks_main? ? { replan_head_sha: head_sha } : {}),
              **(rules ? { joined_from: { "operations" => [] }, head_sha: replan_head_sha } : {})) # more rules may join it meanwhile (joinable?)
      Runs.start!(job_type: PROPOSE_JOB[kind], parameters: { self.class.root_parameter(kind) => root, change_request: id }, actor:)
      true
    end
  end

  # Planned again, a volume's Delete that needs no new approval (Runs::ProposeJob#goes_on?): its apply runs again, with the
  # approval it has.
  def go_on!(actor:)
    self.class.transaction do
      lock!
      raise Runs::Ended unless proposing? && approved_plan_hash && approved_head_sha

      update!(state: "applying", failure: nil, replan_head_sha: nil)
      update!(apply_run: Runs.start!(job_type: APPLY_JOB[kind], parameters: { self.class.root_parameter(kind) => root, change_request: id }, actor:))
    end
  end

  # A new plan waits for approval: after the propose run, or when the merged commit's plan differs or can't be told to be the same.
  # summary: what the worker made of this plan (Runs::ChangeSummary), stored in the same update and marked with the plan's
  # fingerprint, so it can never be shown beside another one's (plan_facts); nil when it couldn't make one.
  def waiting_on!(plan_run:, plan:, head_sha:, base_sha:, summary: nil)
    update!(state: "waiting_for_approval", plan_run:, plan_hash: plan.fingerprint, plan_exact_hash: plan.try(:exact_fingerprint), plan_summary: summary&.merge("plan_hash" => plan.fingerprint), head_sha:, base_sha:, needs_power_off: plan.power_off?,
            approved_plan_hash: nil, approved_head_sha: nil, approved_base_sha: nil, approved_by_label: nil, approved_at: nil, replan_head_sha: nil)
  end

  # The summary of the plan that waits or was approved, or nil: none was made (a change from before CHANGE-PAGE), or the
  # one stored is another plan's.
  def plan_facts
    return nil unless plan_summary.is_a?(Hash) && plan_hash.present? && plan_summary["plan_hash"] == plan_hash

    plan_summary
  end

  # The routes that its apply held back (TUNNEL-ORIGIN-CERT), each a sentence by its hostname: a rename's tunnels each add theirs.
  def held_back = plan_summary.to_h["held_back"].to_h

  def held_back!(words) = update_columns(plan_summary: plan_summary.to_h.merge("held_back" => held_back.merge(words)), updated_at: Time.current)

  # An apply is about to do something outside the console, for the first time (CHANGE-PAGE): written before it does, so a
  # worker that dies halfway is never taken for one that did nothing.
  def touched!
    now = Time.current
    self.class.where(id:, touched_at: nil).update_all(touched_at: now)
    self.touched_at ||= now
    clear_attribute_change(:touched_at)
  end

  # The first play, recorded before it started, never got into the instance: nothing was touched after all.
  def never_touched!
    self.class.where(id:).update_all(touched_at: nil)
    self.touched_at = nil
    clear_attribute_change(:touched_at)
  end

  # Whether it is known that nothing was touched: recorded so, or no apply of it ever ran.
  def untouched?
    return touched_at.nil? if touch_recorded

    touched_at.nil? && Run.where("parameters->>'change_request' = ?", id.to_s).where("job_type LIKE '%apply'").none?
  end

  # Whether a run of it was lost before it started, as far as the records say (Runs.recover_interrupted!). After a restore
  # from a backup (OPS-CONSOLE-RECOVERY) it may have run all the same, after the backup was taken, so no page says that
  # nothing was done, even once it was tried again.
  def start_lost?
    Run.where(job_type: %w[propose apply service_propose service_apply], failure_reason: "not_queued").exists?([ "parameters->>'change_request' = ?", id.to_s ])
  end

  APPROVAL_CLEARED = { approved_plan_hash: nil, approved_head_sha: nil, approved_base_sha: nil, approved_by_label: nil, approved_at: nil, replan_head_sha: nil }.freeze

  # Ends the change as failed, unless it already moved on (a run that failed after setting a new plan to wait).
  # final: it can never go on (Runs::Final), so
  # its approval is cleared and Plan again isn't offered. Failed for good, unmerged, its pull request is closed by a
  # worker run, whatever its kind (CHANGE-PR-CLEANUP).
  # A rename whose Terraform is all done isn't failed by what is left of it (RenameChange#end_rename!).
  # put_back_root: the root its plan found to differ from main, which is put back first (APPLY-MAIN).
  def failed!(from:, message:, final: false, put_back_root: nil)
    return end_rename!(message) if from == "applying" && rename_applied?

    values = { state: "failed", failure: message.to_s.first(1000), put_back_root:, dismissed_at: nil, dismissed_by_label: nil, updated_at: Time.current }
    values.merge!(APPROVAL_CLEARED) if final && !merged?
    failed = self.class.transaction { self.class.where(id:, state: from).update_all(values).positive?.tap { |ended| reload.reopen_taken_back! if ended } }
    if failed && !plan_again?
      Tenant.release!(self) # closed unmerged: its tenant's VLAN and /28 are free again
      RootHold.release!(self) unless merged? # a move closed unmerged holds nothing
      close_pull!(actor: Audit::SYSTEM)
      drop_first_copy!(actor: Audit::SYSTEM)
    end
    InstanceKey.kept!(self) if failed && !merged? && removes_key?
    SshKey.kept!(self) if failed && !merged? && removes_common_key?
    ConsoleKeyRotation.settle!(self) if failed && (rotates_consoles_key? || removes_consoles_key?)
    failed
  end

  private

  # Failed, with nothing of it left to try again.
  def stopped_for_good? = failed? && !legacy? && !plan_again? && !resume?

  def recorded_path(file)
    kind, values = file.find { |key, _| key != "tenant" && key != "moved_from" }
    name, tenant = values.is_a?(Hash) ? values.values_at("name", "tenant") : nil
    case kind
    when "write" then Generated::Writer.path_for(file["tenant"] || root, name)
    when "import" then Generated::MoveFiles::ImportFile.path_for(root, name)
    when "removed" then Generated::MoveFiles::RemovedFile.path_for(source_root, name)
    when "tenants" then Generated::TenantsFile::PATH
    when "deploy_key" then name ? Generated::InstanceKeyFile.path_for(tenant, name) : Generated::DeployKeyFile.path_for(tenant)
    when "old_keys" then Generated::OldKeysFile.path_for(tenant, name)
    when "personal_keys" then Generated::PersonalKeysFile::PATH
    when "removed_keys" then Generated::RemovedKeysFile::PATH
    when "tenant_root" then [ Tenants::Roots.path(tenant), values["file"] ].compact.join("/") # none: the whole folder
    when "access_control" then Generated::AccessControlFile.path_for(tenant, name)
    when "access" then Generated::AccessFile.path_for(name)
    when "tenant_access" then Generated::TenantAccessFile.path_for(tenant)
    when "tunnel" then Generated::TunnelFile.path_for(root, name)
    when "volumes" then Generated::VolumesFile.path_for(root, name)
    when "services" then Generated::ServicesFile.path_for(tenant || root, name)
    else values # deleted
    end
  end

  def roots_checked? = new_record? || will_save_change_to_root? || will_save_change_to_source_root?


  # A services change keeps its file's bytes, rendered against the catalog once, when it is made (review R152-2): any
  # content given is replaced, so the bytes are always the catalog's rendering of the services.
  def render_services_files
    return unless %w[services request].include?(kind) && files_shaped?

    self.files = files.map do |file|
      next file unless file["services"].is_a?(Hash)

      values = file["services"].except("content")
      rendered = Generated::ServicesFile.new(tenant: root, name: values["name"], services: values["services"].to_h, catalog: services_catalog)
      { "services" => values.merge("content" => rendered.content) }
    end
  rescue ServiceCatalog::Invalid, ArgumentError, NoMethodError, TypeError => e
    @services_error = e
  end

  # A request's files (P2-REQUEST): the VM's file; then its services file, naming it (SERVICES-MARKETPLACE), installed
  # after its apply; then the volumes file of each retired instance it attaches a volume from (VOLUME-DISKS part 4),
  # written without them or deleted with its last, each once. Returns the shape the rest of the checks read, or nil when
  # it said why it doesn't fit.
  def request_files_shape(shape)
    return shape unless shape.first == [ "write" ] && shape.size > 1

    rest = (own_files - key_files).drop(1)
    if rest.first.key?("services")
      unless rest.first["services"].is_a?(Hash) && rest.first["services"]["name"] == files.first["write"].to_h["name"]
        errors.add(:files, "must be the instance's file, then its services file, for a request")
        return nil
      end
      rest = rest.drop(1)
    end
    names = rest.map { _1["volumes"].is_a?(Hash) && _1.keys == [ "volumes" ] ? _1["volumes"]["name"].to_s : nil }
    # Each names the volumes the request takes from it (attaches): some of the instance's, none taken twice.
    taken = rest.map { _1["volumes"]["attaches"] if names.all? }
    declared = Array(files.first.dig("write", "volumes")).map { _1.is_a?(Hash) ? _1["path"] : nil }
    attaching = names.all? && taken.all? { _1.is_a?(Array) && _1.any? && _1.all? { |path| declared.include?(path) } } && taken.flatten.uniq.size == taken.flatten.size
    unless names.all? { _1 && Generated::InstanceFile::NAME.match?(_1) } && names.uniq.size == names.size && attaching
      errors.add(:files, "must be the instance's file, then its services file, then the volumes files its volumes leave, for a request")
      return nil
    end
    [ [ "write" ] ]
  end

  # Malformed files leave it empty: files_are_generated_files says why.
  def set_target_path
    return self.target_path = puts_back_several? ? "put_back_several" : "put_back/#{root}" if puts_back?
    return self.target_path = (files_shaped? ? "access_list/#{access_list.to_h['name']}" : nil) if kind == "access_list"

    self.target_path = files_shaped? ? paths.first : nil
  rescue ArgumentError, KeyError, NoMethodError, TypeError, ServiceCatalog::Invalid
    self.target_path = nil
  end

  def files_shaped? = files.is_a?(Array) && files.all?(Hash) && files.any?

  def files_match_kind
    return unless files_shaped? && errors[:files].none?

    return deploy_key_files_match if kind == "deploy_key"
    return common_key_files_match if kind == "ssh_key"
    return errors.add(:files, "can only give the instance it makes its deploy key, once") unless key_files_match?

    shape = (own_files - key_files).map(&:keys)
    if kind == "request"
      shape = request_files_shape(shape)
      return unless shape
    end
    return tunnel_files_match(shape) if kind == "services" && shape.size == 2
    return volume_files_match(shape) if VOLUME_KINDS.include?(kind)
    return detach_files_match(shape) if detach?
    return volume_change_files_match(shape) if VOLUME_CHANGE_KINDS.include?(kind)
    return retire_files_match if kind == "retire" && shape.size > 1
    return rebuild_files_match(shape) if kind == "rebuild"
    return rename_files_match if kind == "rename"
    wanted = { "request" => [ [ "write" ] ], "resize" => [ [ "write" ] ], "retire" => [ [ "delete" ] ], "services" => [ [ "services" ] ] }[kind]
    return errors.add(:files, "must be one #{{ 'retire' => 'delete', 'services' => 'services file' }.fetch(kind, 'write')} for a #{kind}") if wanted && shape != wanted
    return errors.add(:files, "must be one access file, or its deletion, for an access change") if kind == "access" && ![ [ [ "access" ] ], [ [ "tenant_access" ] ], [ [ "delete" ] ] ].include?(shape)
    return errors.add(:files, "must write a tenant's access file, then delete its instances' access files, for a migration") if kind == "access_migrate" && (shape.first != [ "tenant_access" ] || shape.drop(1).empty? || shape.drop(1).any? { _1 != [ "delete" ] })
    return move_files_match if MOVE_KINDS.include?(kind)
    return rail_move_files_match if moves_rail?
    return root_deletion_matches(shape) if kind == "tenant_root"
    return access_list_matches(shape) if kind == "access_list"
    return access_control_matches(shape) if kind == "access_control"
    return put_back_matches(shape) if puts_back?

    errors.add(:files, "must create an instance from an image for a request") if kind == "request" && files.first.dig("write", "image_ovf").blank?
    tenant_file_matches if kind == "tenant"
  end

  # The list of the keys on every instance with one more or one less, then that of the removed ones where it changes.
  def common_key_files_match
    values = files.first["personal_keys"].to_h
    changes = values.values_at("add", "remove").compact
    shape = files.map(&:keys)
    return if [ [ [ "personal_keys" ] ], [ [ "personal_keys" ], [ "removed_keys" ] ] ].include?(shape) && changes.one? && changes.first.is_a?(Hash) && changes.first.present? && values["roots"].present? && (values["add"] || shape.size == 2)

    errors.add(:files, "must add one key to the list of those on every instance, or take one off it")
  end

  # Its key, or its file's deletion, then those that are taken off (the worker adds that file from main, Runs::ProposeJob#list_old_keys!), all one instance's.
  def deploy_key_files_match
    return removal_files_match if removes_key?

    key, old = files.map { |file| file.values.first if file.one? }
    return if [ [ [ "deploy_key" ] ], [ [ "deploy_key" ], [ "old_keys" ] ] ].include?(files.map(&:keys)) && key["tenant"] == root && (old.nil? || old.values_at("tenant", "name") == key.values_at("tenant", "name"))

    errors.add(:files, "must be one instance's deploy key, then those that were taken off it")
  end

  def removal_files_match
    names = paths.filter_map { |path| [ Generated::InstanceKeyFile, Generated::OldKeysFile ].filter_map { _1::PATH.match(path) }.first }
    shapes = [ [ [ "delete" ] ], [ [ "delete" ], [ "old_keys" ] ], [ [ "old_keys" ] ] ]
    return if shapes.include?(files.map(&:keys)) && names.size == paths.size && names.map { _1[:name] }.uniq.one? && names.all? { Tenants::Roots.key_at(_1[:root]) == root }

    errors.add(:files, "must delete one instance's deploy key, and list it with those that were taken off it")
  end

  # The instance's deploy key, which a request writes, and a rebuild while main hasn't got it (InstanceKey).
  def key_files = files.select { _1.key?("deploy_key") || _1.key?("old_keys") }

  def key_files_match?
    return true if key_files.empty? || %w[rename move revert].include?(kind) # which take it along (Runs::ProposeJob#carry_key_file!)
    return false unless %w[request rebuild].include?(kind) && key_files.one? && key_files.first.keys == [ "deploy_key" ] && files.last == key_files.first

    values = key_files.first["deploy_key"]
    values["tenant"] == root && [ nil, files.first["write"].to_h["name"] ].include?(values["name"])
  end

  # A retire of an instance with services, Cloudflare Tunnel or Cloudflare Access (owner, 2026-12-17): its instance
  # file, then its services file (the worker adds it from main, Runs::ProposeJob#retire_services_file!), then its tunnel
  # file, then its access-control file and, when that was the root's last, its root's variables.tf without Cloudflare
  # Access's variables; each only when the instance has it.
  def retire_files_match
    access = Generated::AccessControlFile.path_for(root, instance_name)
    rest = files.drop(1)
    # Its volumes, kept (VOLUME-DISKS): its volumes file, last.
    if rest.last.to_h.key?("volumes")
      return errors.add(:files, "must write the retired instance's own volumes file, with its volumes, for a retire") unless retired_volumes_file?(rest.last["volumes"])

      rest = rest[0...-1]
    end
    rest = rest.drop(1) if rest.first.to_h["delete"] == Generated::InstanceKeyFile.path_for(root, instance_name)
    rest = rest.drop(1) if rest.first.to_h["delete"] == Generated::OldKeysFile.path_for(root, instance_name)
    rest = rest.drop(1) if rest.first.to_h["delete"] == Generated::ServicesFile.path_for(root, instance_name)
    rest = rest.drop(1) if rest.first.to_h["delete"] == Generated::TunnelFile.path_for(root, instance_name)
    had_access = rest.first.to_h["delete"] == access
    rest = rest.drop(1) if had_access
    root_file = rest.first.to_h["tenant_root"]
    rest = rest.drop(1) if had_access && root_file.is_a?(Hash) && root_file.slice("tenant", "file", "access") == { "tenant" => root, "file" => "variables.tf", "access" => false }
    return if rest.empty? && files.first.keys == [ "delete" ]

    access_files = files.any? { _1["delete"] == access || _1.key?("tenant_root") }
    errors.add(:files, access_files ? "must delete the instance's file, then its tunnel file and its access-control file as it has them and, for the root's last, write its variables.tf without Access, for a retire" :
                                      "must be the instance's file, then its tunnel file, for a retire")
  end

  # A rebuild: the instance's file, created from an image, its marker the change's own id (reserved before it is saved,
  # RebuildRequest), so no two rebuilds write the same marker.
  def rebuild_files_match(shape)
    write = files.first["write"]
    return if shape == [ [ "write" ] ] && write.is_a?(Hash) && write["image_ovf"].present? && id.present? && write["rebuild"] == id.to_s

    errors.add(:files, "must write the instance's file from an image, its rebuild marker the change's id, for a rebuild")
  end

  def retired_volumes_file?(values) = values.is_a?(Hash) && values["name"] == instance_name && Array(values["volumes"]).any?

  # An Add: the instance's file, with at least one volume. An Attach: the instance's file, then the volumes file the
  # volume leaves, named for the instance it was on: a retired one, or one it was detached from, this one too.
  def volume_files_match(shape)
    unless shape.first == [ "write" ] && Array(files.first.dig("write", "volumes")).any?
      return errors.add(:files, "must write the instance's file with its volumes for a #{kind}")
    end
    if kind == "volume_add"
      errors.add(:files, "must be the instance's file alone for a volume_add") unless shape.size == 1
      return
    end

    values = files.second.to_h["volumes"]
    return if kind == "volume_attach" && shape.size == 2 && values.is_a?(Hash) && Generated::InstanceFile::NAME.match?(values["name"].to_s)

    errors.add(:files, "must be the instance's file, then the volumes file its volume leaves, for a volume_attach")
  end

  # A Grow or a Delete: the one file that declares the volume, written with it grown (still declared) or without it.
  def volume_change_files_match(shape)
    declared = case shape
    when [ [ "write" ] ] then Array(files.first.dig("write", "volumes"))
    when [ [ "volumes" ] ] then Generated::InstanceFile::NAME.match?(files.first.dig("volumes", "name").to_s) ? Array(files.first.dig("volumes", "volumes")) : nil
    end
    return errors.add(:files, "must be the file that declares the volume, alone, for a #{kind}") unless declared
    return if declared.any? { _1.is_a?(Hash) && _1["path"] == volume_path } == (kind == "volume_grow")

    errors.add(:files, kind == "volume_grow" ? "must still declare the volume it grows" : "must no longer declare the volume it deletes")
  end

  # An allow list's save (ADR 0025): one list, its new addresses, and the roots whose files use it.
  def access_list_matches(shape)
    values = access_list
    return errors.add(:files, "must be one allow list for an access_list change") unless shape == [ [ "access_list" ] ] && values.is_a?(Hash)
    return errors.add(:files, "must name an allow list") unless AccessAllowList::NAME.match?(values["name"].to_s)
    return errors.add(:files, "must list the addresses as the console takes them") unless addresses?(values["addresses"]) && values["addresses"].any?

    errors.add(:files, "must name the tenant roots that use the list") unless values["roots"].is_a?(Array) && values["roots"].any? && (values["roots"] - Tenants::Roots.vm).empty? && values["roots"].first == root
  end

  # Put it back: no file, only the instance it was asked for on, if any.
  def several_match(values)
    tenants, left_out, done = values["tenants"], values.fetch("left_out", {}), values.fetch("done", [])
    whole = values["name"].nil? && (values.keys - %w[name tenants left_out done]).empty? && [ tenants, done ].all?(Array) && left_out.is_a?(Hash) && tenants.any? && tenants.uniq == tenants
    return if whole && (done + left_out.keys - tenants).empty? && (!new_record? || (tenants - Tenants::Roots.vm).empty?) && (tenants + [ root ]).all? { Tenants::Roots::KEY.match?(_1.to_s) }

    errors.add(:files, "must name the tenants that it puts back")
  end

  def put_back_matches(shape)
    values = files.first["put_back"]
    return several_match(values) if shape == [ [ "put_back" ] ] && values.is_a?(Hash) && values.key?("tenants")
    return if shape == [ [ "put_back" ] ] && values.is_a?(Hash) && values.keys == [ "name" ] && (values["name"].nil? || Generated::InstanceFile::NAME.match?(values["name"].to_s))

    errors.add(:files, "must only say which instance it was asked for on, for a put_back")
  end

  # Instances' access-control files, written or deleted, then the variables.tf of roots it adds or takes Access out of,
  # and at most one list it empties.
  def access_control_matches(shape)
    allowed = [ [ "access_control" ], [ "delete" ], [ "tenant_root" ], [ "access_list" ] ]
    return errors.add(:files, "aren't an access_control change's files") unless (shape - allowed).empty? && shape.count([ "access_list" ]) <= 1
    return errors.add(:files, "must write or delete an instance's access-control file first") unless [ [ "access_control" ], [ "delete" ] ].include?(shape.first)

    variables = files.filter_map { _1["tenant_root"] }
    errors.add(:files, "can write only a root's variables.tf, with or without Access") unless variables.all? { _1.is_a?(Hash) && _1["file"] == "variables.tf" && roots.include?(_1["tenant"]) }
    errors.add(:files, "can empty a list only of its addresses") unless access_list.nil? || (AccessAllowList::NAME.match?(access_list["name"].to_s) && access_list["addresses"] == [])
  end

  def addresses?(value) = value.is_a?(Array) && value.all? { _1.is_a?(String) && AccessAllowList.valid_address?(_1) } && value.uniq.size == value.size

  # A services change of Cloudflare Tunnel: the services file, then the same instance's tunnel file written or deleted.
  def tunnel_files_match(shape)
    name = files.first["services"].to_h["name"]
    second = own_files.last
    same = second.key?("tunnel") ? second["tunnel"].to_h["name"] == name : second["delete"] == Generated::TunnelFile.path_for(root, name)
    return if shape.first == [ "services" ] && [ [ "tunnel" ], [ "delete" ] ].include?(shape.last) && same

    errors.add(:files, "must be the instance's services file, then its tunnel file or that file's deletion")
  end

  # A move's files (MoveChange): the VM's file first, in the one shape on the target's port group, imported (no image,
  # vSphere's own disk label); its import file; its services file moved, if it has one; its source files deleted; its
  # removed file; its access file, if it has one. Every file names the one VM. A tidy change deletes the import and removed
  # files; a revert writes the source's files back first.
  MOVE_SHAPES = {
    "move" => [ [ "write" ], [ "import" ], [ "services" ], [ "deploy_key" ], [ "old_keys" ], [ "delete" ], [ "removed" ], [ "access" ] ],
    "tidy" => [ [ "delete" ] ],
    "revert" => [ %w[write tenant], [ "services" ], [ "deploy_key" ], [ "old_keys" ], [ "delete" ], [ "access" ] ]
  }.freeze

  def move_files_match
    shapes = MOVE_SHAPES.fetch(kind)
    return errors.add(:files, "aren't a #{kind}'s files") unless files.all? { shapes.include?(_1.keys) }
    return errors.add(:files, "must all be for one instance") unless paths.map { File.basename(_1)[/\A(?:instance|import|removed|access)_([a-z0-9-]+)\./, 1] }.uniq.size == 1

    case kind
    when "move"
      write = files.first["write"].to_h
      errors.add(:files, "must start with the instance's file") unless files.first.keys == [ "write" ]
      errors.add(:files, "must put the instance on its tenant's port group for a move") unless write["network"] == Generated::InstanceFile::TENANT
      errors.add(:files, "must write the imported shape for a move: no image, disk label Hard disk 1") unless write["image_ovf"].nil? && write["disk_label"] == "Hard disk 1"
      errors.add(:files, "must import the instance and remove it from its source") unless files.count { _1.key?("import") } == 1 && files.count { _1.key?("removed") } == 1
    when "tidy" then errors.add(:files, "must delete the move's import and removed files") unless paths.sort == [ Generated::MoveFiles::ImportFile.path_for(root, instance_name), Generated::MoveFiles::RemovedFile.path_for(source_root, instance_name) ].sort
    else errors.add(:files, "must write the instance's file back in its source first") unless files.first["tenant"] == source_root
    end
  end

  # A tenant change names its tenant, in the file, and its step. The tenants file comes first, then the tenant's own root
  # files: written by change 1 (create), deleted by the last change of its deletion (remove), each all four or none.
  # Write its root (root) is the four root files alone.
  # The port it exposes or closes (ExposeRequest) is what its one file opens, or no longer does.
  def exposure_in_files
    ids = Array(tenant_access_entries.values.first.to_h["openings"]).map { _1["id"] }
    said = Array(exposure["opens"]).map { _1["id"] }
    fits = kind == "access" && said.any? && (exposure["operation"] == "expose" ? (said - ids).empty? : (said & ids).empty?)
    errors.add(:exposure, "must be what its file opens or closes") unless fits
  end

  def tenant_file_matches
    root_files = files.drop(1)
    # The rules of a rail that comes beside others open the ports between them (RailOpenings).
    return tenant_rail_matches(root_files) if tenant_rail && tenant_step != "assign"

    root_files = [] if tenant_step == "assign" && root_files.map { _1.dig("tenant_access", "tenant") } == [ tenant_key ]
    return tenant_root_files_match(files, "write its root") if tenant_step == "root"
    return errors.add(:files, "must be the tenants file first for a tenant change") unless files.first.keys == [ "tenants" ]

    errors.add(:files, "must say which step of a tenant's creation or deletion this is") unless TENANT_STEPS.include?(tenant_step)
    case tenant_step
    when "create" then tenant_root_files_match(root_files, "create its tenant") if root_files.any?
    when "remove" then tenant_root_deletes_match(root_files) if root_files.any?
    else errors.add(:files, "must be the tenants file alone for this step") if root_files.any?
    end
    entry = files.first.dig("tenants", "entries").find { _1["tenant"] == tenant_key }
    if tenant_step == "remove"
      errors.add(:files, "must leave out the tenant it removes") if entry
    else
      errors.add(:files, "must hold the tenant it's for") unless entry
      errors.add(:files, "must leave out the interface of the tenant it drops") if tenant_step == "drop" && entry && entry["interface"]
    end
  end

  # One rail's: the tenants file with it, without its interface, or without it, then the tenant's root file that names its rails
  # (create, remove), or its rules without that rail's (drop).
  def tenant_rail_matches(rest)
    return errors.add(:files, "must name one of its tenant's rails") unless TenantRail.keys_of(tenant_key).include?(tenant_rail) && %w[create drop remove].include?(tenant_step)

    fits = if tenant_step == "drop" then rest.empty? || (rest.one? && (rest.first.dig("tenant_access", "tenant") == tenant_key || rest.first == { "delete" => Generated::TenantAccessFile.path_for(tenant_key) }))
    else rest.one? && rest.first["tenant_root"].to_h.values_at("tenant", "file") == [ tenant_key, "providers.tf" ]
    end
    errors.add(:files, "must be the tenants file and what else of its tenant names the rail") unless fits
    entry = files.first.dig("tenants", "entries").find { Generated::TenantsFile.key_of(_1) == tenant_rail }
    errors.add(:files, "must #{tenant_step == 'remove' ? 'leave out' : 'hold'} the rail it's for") unless entry.present? == (tenant_step != "remove")
    errors.add(:files, "must leave out the interface of the rail") if entry && entry["interface"]
  end

  # A legacy tenant's deletion (LEGACY-TENANT-DELETE): its one entry names its own root's tenant, a legacy one, and the
  # step delete; the folder is its root's, whole.
  def root_deletion_matches(shape)
    values = files.first["tenant_root"]
    return if shape == [ [ "tenant_root" ] ] && values.is_a?(Hash) && values == { "tenant" => root, "step" => "delete" } && Tenants::Roots.legacy?(root)

    errors.add(:files, "must delete one legacy tenant's own root, whole, for a tenant_root change")
  end

  # The tenant's four root files, each once, in the tenant's own root (Generated::TenantRoot).
  def tenant_root_files_match(list, what)
    values = list.map { _1["tenant_root"] }
    return errors.add(:files, "must be the tenant's four root files to #{what}") unless list.all? { _1.keys == [ "tenant_root" ] } && values.all?(Hash)
    return errors.add(:files, "must name one tenant") unless values.map { _1["tenant"] }.uniq == [ tenant_key ]

    errors.add(:files, "must be #{Generated::TenantRoot::FILES.to_sentence} to #{what}") unless values.map { _1["file"] } == Generated::TenantRoot::FILES
  end

  def tenant_root_deletes_match(list)
    paths = list.map { _1["delete"] } - [ Generated::DeployKeyFile.path_for(tenant_key) ] # which the worker adds when main has it
    return if list.all? { _1.keys == [ "delete" ] } && [ [], Generated::TenantRoot.paths(tenant_key) ].include?(paths)

    errors.add(:files, "can delete only #{Tenants::Roots.label(tenant_key)}'s root files, all four, and its deploy key when removing it")
  end

  # An image retirement deleted (P3-PROMOTE): its OVA is gone, so a plan of the file would fail. propose! holds the image
  # lock while this runs, so a retirement can't start between the check and the change existing (R114-6).
  def image_not_retired
    return unless new_record? && files_shaped?

    named = files.filter_map { _1.dig("write", "image_ovf") }
    errors.add(:files, "name an image that was retired: request it again") if named.any? && Image.where(ova_path: named).where.not(retired_at: nil).exists?
  end

  # A move deletes the VM's instance and services files in its source; a tidy change its import and removed files; a
  # revert the target's instance, services and import files and the source's removed file.
  def move_delete_allowed(path)
    allowed = { "move" => { source_root => [ Generated::Writer::PATH, Generated::ServicesFile::PATH, Generated::InstanceKeyFile::PATH, Generated::OldKeysFile::PATH ] },
                "tidy" => { root => [ Generated::MoveFiles::ImportFile::PATH ], source_root => [ Generated::MoveFiles::RemovedFile::PATH ] },
                "revert" => { root => [ Generated::Writer::PATH, Generated::ServicesFile::PATH, Generated::InstanceKeyFile::PATH, Generated::OldKeysFile::PATH, Generated::MoveFiles::ImportFile::PATH ],
                              source_root => [ Generated::MoveFiles::RemovedFile::PATH ] } }.fetch(kind)
    ok = allowed.any? { |key, patterns| patterns.any? { (match = _1.match(path)) && Tenants::Roots.key_at(match[:root]) == key } }
    errors.add(:files, "can't delete #{path} in a #{kind}") unless ok
  end

  def files_are_generated_files
    return errors.add(:files, "must list at least one file") unless files.is_a?(Array) && files.any?
    if @services_error
      return errors.add(:files, @services_error.is_a?(ServiceCatalog::Invalid) ? "don't fit the service catalog: #{@services_error.message}" : "aren't generated files (#{@services_error.class.name.demodulize})")
    end

    file_operations.each do |operation, target|
      next unless operation == :delete # a tenant_root change's folder is checked with its kind (root_deletion_matches)
      next if kind == "deploy_key" # its instance's own (removal_files_match)

      if kind == "access"
        errors.add(:files, "can delete only access files") unless Generated::AccessFile::PATH.match?(target.to_s) || Generated::TenantAccessFile::PATH.match?(target.to_s)
        next
      end
      if kind == "access_migrate"
        errors.add(:files, "can delete only instances' access files in a migration") unless Generated::AccessFile::PATH.match?(target.to_s)
        next
      end
      next if kind == "retire" && target.to_s == Generated::AccessControlFile.path_for(root, instance_name) # its Cloudflare Access (owner, 2026-12-17)
      if kind == "access_control"
        match = Generated::AccessControlFile::PATH.match(target.to_s)
        errors.add(:files, "can delete only instances' access-control files in a new tenant's root") unless match && Tenants::Roots.vm.include?(Tenants::Roots.key_at(match[:root]))
        next
      end
      next rename_delete_allowed(target.to_s) if kind == "rename"
      next if kind == "tenant" # its root's files, checked with its step (tenant_root_deletes_match)
      next move_delete_allowed(target.to_s) if MOVE_KINDS.include?(kind)
      next if (moves_rail? || (kind == "services" && closes_reach?)) && target.to_s == Generated::TenantAccessFile.path_for(root) # its last rules

      match = Generated::Writer::PATH.match(target.to_s) || (Generated::TunnelFile::PATH.match(target.to_s) if %w[services retire].include?(kind)) ||
              ([ Generated::ServicesFile, Generated::InstanceKeyFile, Generated::OldKeysFile ].filter_map { _1::PATH.match(target.to_s) }.first if kind == "retire") ||
              (Generated::VolumesFile::PATH.match(target.to_s) if %w[volume_attach volume_delete request].include?(kind))
      errors.add(:files, "can delete only #{Tenants::Roots.label(root)}'s instance files") unless match && Tenants::Roots.key_at(match[:root]) == root
    end
    errors.add(:files, "can't name one file twice") if paths.uniq.size != paths.size
  rescue ArgumentError, KeyError, NoMethodError, TypeError => e
    errors.add(:files, "aren't generated files (#{e.class.name.demodulize})")
  end
end
